-- The loaded arrangement and the window slots persist across provider activations. Each binding's source and
-- listeners end with its activation.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local arrangementContract = require '@lunette-contracts/arrangement'
local migration = require '@lunette-contracts/arrangement-migration'
local panelProperties = require '@lunette-contracts/panel-properties'
local panelsContract = require '@lunette-contracts/panels'
local returningWindows = require '@lunette-contracts/returning-windows'
local rulesContract = require '@lunette-contracts/rules'
local tagsContract = require '@lunette-contracts/tags'
local frameContract = require '@lunette-contracts/frame'
local uiHostContract = require '@lunette-contracts/ui-host'
local vocabulary = require '@lunette-contracts/vocabulary'
local format = require './format'
local logging = require '@lunette-plugins/diagnostics/desktop-logging'
local listeners = require '@lunette-plugins/registration/listeners'
local slots = require './slots'
local capture = require './capture'
local properties = require './properties'
local returning = require './returning'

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
  ) -> (arrangementContract.Service, migration.Service, returningWindows.Service, (vocabulary.Surface) -> ()),
}

state.FILE = 'arrangement.state'

local function report(message: string): ()
  logging.report(message, 'warn')
end

-- Between the source that places a window in front of its application's others and the pose that the user gave it.
local RETURNING = vocabulary.PRECEDENCE.persisted
  + (vocabulary.PRECEDENCE.native - vocabulary.PRECEDENCE.persisted) * 0.75

-- A recognised window that displaces another at its place moves it when they stand closer than this, in metres.
local COINCIDENT = 0.01

-- How often the arrangement is saved for windows that show another page, moved to another workspace, or closed, in
-- seconds. Such changes come with no drop, and lunette can end without a quit. A save takes several milliseconds of a
-- frame, so it does not follow every page.
local SAVE_INTERVAL = 30

local function windowId(entry: format.Entry): panelProperties.PanelId
  return { kind = 'window', appId = entry.key, slot = entry.slot }
end

function state.new(file: string, recognitionTime: number): State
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
  local comeback: returning.Returning
  local held = slots.new(function(window: lunette.Window, key: string, slot: number): boolean
    return comeback:keeps(window, key, slot)
  end)
  comeback = returning.new(recognitionTime, held)
  local store = properties.new {
    loaded = loadedFile.entries,
    held = held,
    report = report,
  }

  for _, entry in arrangement.entries do
    if entry.kind == 'window' and entry.title then
      comeback:expect { entry = entry, properties = store:saved(windowId(entry)) }
    end
  end
  local function borrows(window: lunette.Window): boolean
    local key, slot = held:last(window)
    return key ~= nil and slot ~= nil and comeback:borrows(window, key, slot)
  end

  local function writeFile(wanted: format.File): (boolean, string?)
    local written, failure = pcall(lunette.saveFile, directory, file, format.render(wanted))
    if not written then
      return false, `{path} could not be written: {tostring(failure)}`
    end
    return true, nil
  end

  -- Each unmatched entry is reported once per loaded or saved arrangement, unless its window can still come back.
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
        if not reportedStale[entry] and not entry.title then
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
    ): (arrangementContract.Service, migration.Service, returningWindows.Service, (
      vocabulary.Surface
    ) -> ())
      local changed = listeners.new<<returningWindows.Listener>>(context)
      local function announce(change: returningWindows.Change): ()
        changed:each('arrangement: a returning window listener', function(listener: returningWindows.Listener): ()
          listener.run(change)
        end)
      end
      -- Starts to compare a window that took a new slot. A kept slot shows that its window never closed.
      local function meet(panel: panelsContract.Panel): ()
        if panel.dead or panel.kind ~= 'window' then
          return
        end
        local window = panel.source
        local slot = held:hold(window)
        local arrival = held:arrival(window)
        local key = held:last(window)
        if not slot or not key then
          return
        elseif arrival == 'kept' then
          comeback:present(key, slot)
        elseif arrival == 'new' then
          comeback:opened(window, key, panel.workspaceTarget ~= nil)
        end
      end
      held:prune()
      store:bind(context, panels, frame, uiHostGetter)
      for _, panel in panels:all() do
        meet(panel)
      end
      rules:addSource(context, {
        name = 'desktop.persist',
        precedence = vocabulary.PRECEDENCE.persisted,
        resolve = function(window: lunette.Window): rulesContract.Properties?
          return capture.answer(capture.slotsFor(arrangement), held, window)
        end,
      })
      -- The place of the slot over the pose in front of the application's other windows: for the windows that an
      -- application opens again, and for a window that a source reload places again.
      rules:addSource(context, {
        name = 'desktop.persist.returning',
        precedence = RETURNING,
        resolve = function(window: lunette.Window): rulesContract.Properties?
          local key = held:key { kind = 'window', source = window }
          if not key or not (held:kept(window) or comeback:reopens(window, key)) then
            return nil
          end
          local answer = capture.answer(capture.slotsFor(arrangement), held, window)
          return if answer then { pose = answer.pose } else nil
        end,
      })
      restore(context, panels, tags)
      panels:onAdded(context, {
        run = function(target: panelsContract.Panel)
          meet(target)
          applyingSaved(function(): number
            capture.arrived(held, context, panels, tags, arrangement, target)
            return 0
          end)
        end,
      })
      local pending = false
      -- Whether the arrangement holds changes that the file does not.
      local unsaved = false
      local checked = 0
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
        arrangement = capture.merge(arrangement, capture.capture(held, panels, tags, arrangement, borrows))
      end
      local function save(): (boolean, string?)
        pending, unsaved = false, false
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
      local function outdated(): boolean
        if unsaved then
          return true
        end
        local available = capture.slotsFor(arrangement)
        for _, window in held:windows() do
          local key, slot = held:last(window)
          if key and slot and not comeback:waits(window) and not borrows(window) then
            if capture.outdated(available, window, key, slot) then
              return true
            end
          end
        end
        return false
      end
      -- A window that is not recognised keeps the slot that it opened in, with the tags that the slot saved.
      local function settle(window: lunette.Window): ()
        local panel = panels:forSource(window)
        local slot = held:held(window)
        local key = held:last(window)
        if not panel or panel.dead or not slot or not key then
          return
        end
        local entry = capture.slotsFor(arrangement)[capture.slotKey('window', key, slot)]
        if entry and entry.title then
          capture.applyTags(context, tags, panel, entry)
        end
      end

      local function recognise(match: returning.Match): ()
        local window, entry = match.window, match.absent.entry
        local panel = panels:forSource(window)
        local before = held:held(window)
        if not panel or panel.dead or not before then
          comeback:expect(match.absent)
          return
        end
        local displaced = held:move(window, entry.slot)
        held:commit(window)
        -- A save before the client answers the size request reads the sizes from here.
        arrangement = capture.merge(arrangement, { entries = { entry } })
        capture.apply(context, tags, panel, entry)
        -- The saved pose is the window's own from here on, so a source reload keeps it over the arrangement's order.
        window:setProperty(vocabulary.POSE_PROPERTY, entry.pose)
        store:adopt(panel, match.absent.properties)
        local other = if displaced then panels:forSource(displaced) else nil
        if other and not other.dead and displaced then
          local place = capture.slotsFor(arrangement)[capture.slotKey('window', entry.key, before)]
          local apart = vector.create(other.pose:getPosition()) - vector.create(panel.pose:getPosition())
          if place and (comeback:stands(displaced) or vector.magnitude(apart) < COINCIDENT) then
            capture.lend(other, place)
          end
          if comeback:waits(displaced) then
            store:adopt(other, store:saved { kind = 'window', appId = entry.key, slot = before })
          else
            -- The user placed this window, so its properties move to its new slot with it.
            store:adopt(
              other,
              panelProperties.propertiesOf {
                curve = other.curve,
                curveAxis = other.curveAxis,
                inputLocked = other.locked,
                transformLocked = other.transformLocked,
              }
            )
          end
          announce { panel = other, recognised = false }
        end
        announce { panel = panel, recognised = true, workspace = entry.workspace }
      end

      panels:onRemoved(context, {
        run = function(target: panelsContract.Panel): ()
          if target.kind ~= 'window' or not target.source.dead then
            return
          end
          local window = target.source
          local key, slot = held:last(window)
          if not key or not slot then
            return
          end
          -- A window that closes this early leaves the slot to the window that saved it.
          local borrowed = comeback:borrows(window, key, slot)
          comeback:settle(window)
          held:release(window)
          if borrowed then
            return
          end
          -- A window that cannot be recognised leaves its slot the place that the last save gave it.
          local entry = capture.closed(arrangement, target, key, slot)
          if entry.title then
            dropped[capture.slotKey('window', key, slot)] = nil
            arrangement = capture.merge(arrangement, { entries = { entry } })
            comeback:closed(window, entry, store:saved(windowId(entry)))
            unsaved = true
          end
        end,
      })
      frame:onUpdate(context, {
        phase = 'overlay',
        order = 900,
        run = function(dt: number): ()
          local step = comeback:step(dt)
          if #step.forgotten > 0 then
            arrangement = capture.forget(arrangement, step.forgotten)
            unsaved = true
          end
          if #step.matches > 0 or #step.settled > 0 or step.finished then
            applyingSaved(function(): number
              for _, match in step.matches do
                recognise(match)
              end
              for _, window in step.settled do
                settle(window)
              end
              return 0
            end)
            for _, window in held:windows() do
              if not comeback:waits(window) and not borrows(window) then
                held:commit(window)
              end
            end
            pending = true
          end
          checked += dt
          if checked >= SAVE_INTERVAL and not declined then
            checked = 0
            pending = pending or outdated()
          end
        end,
      })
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
      local returns: returningWindows.Service = {
        onChanged = function(
          _service: returningWindows.Service,
          owner: plugin.Owner,
          listener: returningWindows.Listener
        ): plugin.Effect
          listeners.check('returning windows onChanged', listener)
          return changed:add(owner, listener)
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
        returns,
        function(surface: vocabulary.Surface): ()
          if applying then
            return
          end
          pending = true
          if surface.kind == 'window' then
            comeback:settle(surface.source)
          end
          -- Keep the drop pose if the panel closes before the next capture.
          if surface.kind == 'window' or surface.kind == 'monitor' then
            local panel = panels:forSource(surface.source)
            -- A window that borrows a slot is saved once its application has opened its windows.
            local entry = if panel and not (panel.kind == 'window' and borrows(panel.source))
              then capture.capturePanel(held, panels, tags, panel, capture.slotsFor(arrangement))
              else nil
            if entry then
              dropped[capture.slotKey(entry.kind, entry.key, entry.slot)] = entry
            end
          end
        end
    end,
  }
end

return state
