-- The loaded arrangement and the window slots persist across provider activations. Each binding's source and
-- listeners end with its activation.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local arrangementContract = require '@lunette-contracts/arrangement'
local migration = require '@lunette-contracts/arrangement-migration'
local panelProperties = require '@lunette-contracts/panel-properties'
local panelsContract = require '@lunette-contracts/panels'
local rulesContract = require '@lunette-contracts/rules'
local tagsContract = require '@lunette-contracts/tags'
local frameContract = require '@lunette-contracts/frame'
local uiHostContract = require '@lunette-contracts/ui-host'
local vocabulary = require '@lunette-contracts/vocabulary'
local format = require './format'
local logging = require '@lunette-plugins/diagnostics/desktop-logging'
local slots = require './slots'
local capture = require './capture'
local properties = require './properties'

local state = {}

export type State = {
  read bind: (
    State,
    plugin.Context,
    panelsContract.Service,
    tagsContract.Service,
    rulesContract.Service,
    frameContract.Service,
    (() -> plugin.Connection<uiHostContract.Service>?)?
  ) -> (arrangementContract.Service, migration.Service, (vocabulary.Surface) -> ()),
}

state.FILE = 'arrangement.state'

local function report(message: string): ()
  logging.report(message, 'warn')
end

function state.new(file: string): State
  local directory = lovr.filesystem.getSaveDirectory()
  local path = directory .. '/' .. file
  local text, readFailure = lovr.filesystem.read(path)
  local arrangement: format.File = { entries = {} }
  -- The file as first loaded, kept for the properties store's version 1 and 2 input-lock migration.
  local loadedFile: format.File = { entries = {} }
  -- A refused file is left alone: saving over it would discard what this version cannot read.
  local declined: string? = nil
  local needsWorkspaceMigration = false
  if text then
    local loaded = format.read(text)
    if loaded.kind == 'arrangement' then
      arrangement = loaded.file
      needsWorkspaceMigration = format.pendingMigration(arrangement)
      if #loaded.skipped > 0 then
        declined = path .. ' has unreadable entries, so it is left alone: ' .. table.concat(loaded.skipped, '; ')
        report(declined)
      else
        loadedFile = loaded.file
      end
    elseif loaded.kind == 'broken' then
      declined = path .. ' could not be read: ' .. loaded.message .. ', so it is left alone'
      report(declined)
    else
      declined = path
        .. ' was written by version '
        .. loaded.found
        .. ', and this lunette reads through version '
        .. format.VERSION
        .. ', so it is left alone'
      report(declined)
    end
  elseif readFailure and readFailure ~= 'Not found' then
    declined = `{path} could not be read: {readFailure}, so it is left alone`
    report(declined)
  end
  -- Held slots keep live windows on their slots across provider outages.
  local held = slots.new()
  local store = properties.new {
    loaded = loadedFile.entries,
    held = held,
    report = report,
  }

  local function writeFile(wanted: format.File): (boolean, string?)
    local written, failure = pcall(lunette.saveFile, directory, file, format.render(wanted))
    if not written then
      return false, `{path} could not be written: {tostring(failure)}`
    end
    return true, nil
  end

  -- Each unmatched entry is reported once per loaded or saved arrangement.
  local reportedStale: { [format.Entry]: boolean } = setmetatable({} :: { [format.Entry]: boolean }, { __mode = 'k' })
  local applying = false
  local function applyingSaved(run: () -> number): number
    local previous = applying
    applying = true
    local ok, result = pcall(run)
    applying = previous
    if not ok then
      error(result, 0)
    end
    return result
  end
  local function restore(context: plugin.Context, panels: panelsContract.Service, tags: tagsContract.Service): number
    local restored = applyingSaved(function(): number
      local matched, stale = capture.restore(held, context, panels, tags, arrangement)
      for _, entry in ipairs(stale) do
        if not reportedStale[entry] then
          reportedStale[entry] = true
          report('nothing matched the saved ' .. entry.kind .. " '" .. entry.key .. "'")
        end
      end
      return #matched
    end)
    store:restore()
    return restored
  end

  return {
    bind = function(
      _self: State,
      context: plugin.Context,
      panels: panelsContract.Service,
      tags: tagsContract.Service,
      rules: rulesContract.Service,
      frame: frameContract.Service,
      uiHostGetter: (() -> plugin.Connection<uiHostContract.Service>?)?
    ): (arrangementContract.Service, migration.Service, (vocabulary.Surface) -> ())
      store:bind(context, panels, frame, uiHostGetter)
      rules:addSource(context, {
        name = 'desktop.persist',
        precedence = vocabulary.PRECEDENCE.persisted,
        resolve = function(window: lunette.Window): rulesContract.Properties?
          return capture.answer(capture.slotsFor(arrangement), held, window)
        end,
      })
      restore(context, panels, tags)
      panels:onAdded(context, {
        run = function(target: panelsContract.Panel)
          applyingSaved(function(): number
            capture.arrived(held, context, panels, tags, arrangement, target)
            return 0
          end)
        end,
      })
      local pending = false
      local dropped: { [string]: format.Entry } = {}
      -- A failed arrangement write leaves the latest capture available for restore and retry.
      local function capturePlacement(): ()
        if next(dropped) then
          local entries: { format.Entry } = {}
          for _, entry in dropped do
            entries[#entries + 1] = entry
          end
          arrangement = capture.merge(arrangement, { entries = entries })
          table.clear(dropped)
        end
        arrangement = capture.merge(arrangement, capture.capture(held, panels, tags))
      end
      local function save(): (boolean, string?)
        pending = false
        if declined then
          return false, declined
        end
        local stored, storeMessage = store:save()
        if not stored then
          return false, storeMessage
        end
        capturePlacement()
        return writeFile(arrangement)
      end
      local function flush(): ()
        if not pending then
          return
        end
        local written, message = save()
        if not written and message then
          report(message)
        end
      end
      frame:onUpdate(context, { phase = 'overlay', order = 1000, run = flush })
      -- Cleanup runs after this context becomes inactive, while its required services remain available.
      context:effect(function(): () -> ()
        return flush
      end)

      local migrating = false
      local bridge: migration.Service = {
        migrate = function(
          _service: migration.Service,
          workspaceTags: { string },
          persist: migration.Persist
        ): (boolean, string?)
          if not context:active() then
            return false, 'arrangement migration: the provider is inactive'
          elseif declined then
            return false, declined
          elseif not needsWorkspaceMigration then
            return true, nil
          elseif migrating then
            return false, 'arrangement migration: a migration is already in progress'
          end
          local legacy = capture.legacyEntries(arrangement)
          local locksSaved, lockFailure = store:migrateLocks()
          if not locksSaved then
            return false, lockFailure
          end
          migrating = true
          local called, persisted, message = pcall(persist, legacy)
          migrating = false
          if not called then
            error(persisted, 0)
          elseif persisted ~= true then
            return false, message or 'arrangement migration: the workspace store was not saved'
          end
          if not context:active() then
            return false, 'arrangement migration: the provider is inactive'
          end
          -- A queued drop may outlive its panel. Merge it before removing legacy tags from the saved entries.
          if pending or next(dropped) then
            capturePlacement()
          end
          local updated = capture.workspaceMigration(arrangement, workspaceTags)
          local written, failure = writeFile(updated)
          if not written then
            return false, `{tostring(failure)}; keep both files and retry workspace migration with this lunette version`
          end
          arrangement = updated
          needsWorkspaceMigration = false
          pending = false
          applyingSaved(function(): number
            capture.restoreTags(held, context, panels, tags, arrangement)
            return 0
          end)
          return true, nil
        end,
        panelId = function(_service: migration.Service, panel: panelsContract.Panel): panelProperties.PanelId?
          return if context:active() then capture.panelId(held, panels, panel) else nil
        end,
      }
      return {
        save = function(_service: arrangementContract.Service): (boolean, string?)
          if not context:active() then
            return false, 'arrangement save: the provider is inactive'
          end
          return save()
        end,
        restore = function(_service: arrangementContract.Service): number
          if not context:active() then
            return 0
          end
          return restore(context, panels, tags)
        end,
      },
        bridge,
        function(surface: vocabulary.Surface): ()
          if applying then
            return
          end
          pending = true
          -- Keep the drop pose if the panel closes before the next capture.
          if surface.kind == 'window' or surface.kind == 'monitor' then
            local panel = panels:forSource(surface.source)
            local entry = if panel then capture.capturePanel(held, panels, tags, panel) else nil
            if entry then
              dropped[capture.slotKey(entry.kind, entry.key, entry.slot)] = entry
            end
          end
        end
    end,
  }
end

return state
