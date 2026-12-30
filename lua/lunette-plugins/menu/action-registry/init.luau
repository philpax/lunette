-- Stores owner-scoped menu actions without rendering or selecting desktop policy.

local plugin = require '@lunette-plugin'
local contract = require '@lunette-contracts/menu'
local inspection = require '@lunette-contracts/inspection'
local vocabulary = require '@lunette-contracts/vocabulary'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local listeners = require '@lunette-plugins/registration/listeners'
local snapshot = require '@self/private/snapshot'

export type Config = {}
export type Settings = {}
export type Service = contract.Service

-- A global action carries `run` or `submenu`, and a panel action carries `panel`. Release clears them so a late call
-- finds nothing.
type Entry = {
  owner: contract.Owner,
  action: snapshot.Metadata,
  run: (() -> ())?,
  submenu: (() -> unknown)?,
  panel: snapshot.PanelCallbacks?,
  token: contract.Token,
  enabled: boolean,
  disabledReason: string?,
  selected: boolean,
  icon: string?,
}

-- What one panel action answers for one surface. A disabled action carries its reason when it has one.
type Evaluation = { enabled: boolean, reason: string? }

type Row = { read id: string, read label: string, read group: string }

-- The reason of an action whose check for a surface raised an error.
local UNAVAILABLE = 'The action could not check its availability.'

local function precedes(first: Row, second: Row): boolean
  if first.group ~= second.group then
    return first.group < second.group
  end
  if first.label ~= second.label then
    return first.label < second.label
  end
  return first.id < second.id
end

local function token(): contract.Token
  return table.freeze { kind = 'menu-token' } :: contract.Token
end

local function create(context: plugin.Context): contract.Service
  -- Global and panel actions keep separate id namespaces: a panel action is offered per surface by a context menu, a
  -- global action is listed once by the wrist menu, and a plugin such as history contributes the same Undo to both.
  local globals: { [string]: Entry } = {}
  local panels: { [string]: Entry } = {}
  local changed = listeners.new<<() -> ()>>(context)
  -- What each listed submenu item runs. Weakly keyed, so a list that its consumer drops is collected.
  local items: { [contract.Token]: { entry: Entry, run: (contract.Origin) -> () } } = setmetatable({}, { __mode = 'k' }) :: any

  local function announce(): ()
    changed:each('menu onChanged', function(run: () -> ()): ()
      run()
    end)
  end

  local function live(byId: { [string]: Entry }, entry: Entry): boolean
    return context:active() and byId[entry.action.id] == entry and context:owns(entry.owner)
  end

  -- The entries that are live now, so a callback that registers or disposes during iteration cannot disturb it.
  local function liveEntries(byId: { [string]: Entry }): { Entry }
    local result: { Entry } = {}
    for _, entry in pairs(byId) do
      if live(byId, entry) then
        result[#result + 1] = entry
      end
    end
    return result
  end

  local function listed(): { contract.Descriptor }
    local result: { contract.Descriptor } = {}
    for _, entry in liveEntries(globals) do
      local action = entry.action
      result[#result + 1] = {
        id = action.id,
        label = action.label,
        group = action.group,
        order = action.order,
        icon = entry.icon,
        enabled = entry.enabled and entry.disabledReason == nil,
        disabledReason = entry.disabledReason,
        selected = entry.selected,
        submenu = entry.submenu ~= nil,
        token = entry.token,
      }
    end
    table.sort(result, precedes)
    return result
  end

  -- The global action of an id, while it is live, enabled, and the one the caller's token names.
  local function usable(id: string, expected: contract.Token?): Entry?
    local entry = globals[id]
    if
      not entry
      or not live(globals, entry)
      or not entry.enabled
      or entry.disabledReason ~= nil
      or (expected ~= nil and not rawequal(expected, entry.token))
    then
      return nil
    end
    return entry
  end

  local function label(operation: string, entry: Entry): string
    return operation .. ': ' .. entry.action.id .. ' owned by ' .. plugin.ownerLabel(entry.owner)
  end

  -- Answers nil when the action does not offer itself for the surface. A check that raises or answers a value outside
  -- its type is reported; it hides an offer and disables an action.
  local function evaluate(entry: Entry, surface: vocabulary.Surface): Evaluation?
    local panel = entry.panel
    if not panel or surface.dead then
      return nil
    end
    local offers = panel.offers
    if offers then
      local offered = false
      protected.call(label('menu offers', entry), function(): ()
        local answer = offers(surface)
        if type(answer) ~= 'boolean' then
          error('offers is a boolean, not a ' .. type(answer), 0)
        end
        offered = answer
      end)
      if not offered then
        return nil
      end
    end
    if entry.disabledReason ~= nil or not entry.enabled then
      return { enabled = false, reason = entry.disabledReason }
    end
    local check = panel.disabledReason
    if check then
      local reason: string? = nil
      local checked = protected.call(label('menu disabledReason', entry), function(): ()
        local answer = check(surface)
        if answer ~= nil and (type(answer) ~= 'string' or answer == '') then
          error('disabledReason is a non-empty string or nil, not ' .. tostring(answer), 0)
        end
        reason = answer
      end)
      if not checked then
        reason = UNAVAILABLE
      end
      if reason ~= nil then
        return { enabled = false, reason = reason }
      end
    end
    return { enabled = true }
  end

  local function listedPanel(surface: vocabulary.Surface): { contract.PanelDescriptor }
    local result: { contract.PanelDescriptor } = {}
    for _, entry in liveEntries(panels) do
      local evaluation = evaluate(entry, surface)
      if evaluation then
        local action = entry.action
        local check = entry.panel and entry.panel.trailing
        local trailing: string? = nil
        if check then
          protected.call(label('menu trailing', entry), function(): ()
            local answer = check(surface)
            if answer ~= nil and (type(answer) ~= 'string' or answer == '') then
              error('trailing is a non-empty string or nil, not ' .. tostring(answer), 0)
            end
            trailing = answer
          end)
        end
        if not live(panels, entry) or surface.dead then
          continue
        end
        result[#result + 1] = {
          id = action.id,
          label = action.label,
          group = action.group,
          icon = entry.icon,
          enabled = evaluation.enabled,
          disabledReason = evaluation.reason,
          trailing = trailing,
          token = entry.token,
        }
      end
    end
    table.sort(result, precedes)
    return result
  end

  -- An owner fails ownership checks while the runtime releases one of its effects, so an explicit dispose announces
  -- after the release returns.
  local function attach(
    operation: string,
    byId: { [string]: Entry },
    owner: contract.Owner,
    entry: Entry,
    capture: (unknown) -> contract.State
  ): contract.Registration
    local id = entry.action.id
    local disposing = false
    local acquired = context:acquire(owner, function(): () -> ()
      if byId[id] then
        error(operation .. ': ' .. id .. ' is already registered', 0)
      end
      byId[id] = entry
      return function(): ()
        entry.run = nil
        entry.submenu = nil
        entry.panel = nil
        if byId[id] == entry then
          byId[id] = nil
          if not disposing then
            announce()
          end
        end
      end
    end)
    announce()
    return table.freeze {
      update = function(_registration: contract.Registration, state: contract.State): boolean
        local captured = capture(state)
        if not live(byId, entry) then
          return false
        end
        local enabled = if captured.enabled ~= nil then captured.enabled else entry.enabled
        local selected = if captured.selected ~= nil then captured.selected else entry.selected
        local icon = captured.icon or entry.icon
        local disabledReason = entry.disabledReason
        if captured.disabledReason == false then
          disabledReason = nil
        elseif captured.disabledReason ~= nil then
          disabledReason = captured.disabledReason
        end
        if
          enabled ~= entry.enabled
          or selected ~= entry.selected
          or icon ~= entry.icon
          or disabledReason ~= entry.disabledReason
        then
          entry.enabled, entry.selected, entry.icon = enabled, selected, icon
          entry.disabledReason = disabledReason
          announce()
        end
        return true
      end,
      dispose = function(_registration: contract.Registration): ()
        disposing = true
        local disposed, failure = pcall(acquired.dispose, acquired)
        disposing = false
        announce()
        if not disposed then
          error(failure, 0)
        end
      end,
    }
  end

  local function checkRegistrable(operation: string, owner: contract.Owner): ()
    if not context:active() then
      error(operation .. ': the provider is inactive', 3)
    end
    context:checkOwner(owner)
  end

  local function checkSurface(operation: string, surface: unknown): ()
    if type(surface) ~= 'table' then
      error(operation .. ': surface is a surface, not a ' .. type(surface), 3)
    end
  end

  return {
    register = function(_self: contract.Service, owner: contract.Owner, action: contract.Action): contract.Registration
      checkRegistrable('menu register', owner)
      local captured, run, submenu = snapshot.action(action)
      local entry: Entry = {
        owner = owner,
        action = captured,
        run = run,
        submenu = submenu,
        token = token(),
        enabled = captured.enabled,
        disabledReason = captured.disabledReason,
        selected = captured.selected,
        icon = captured.icon,
      }
      return attach('menu register', globals, owner, entry, snapshot.state)
    end,
    registerPanelAction = function(
      _self: contract.Service,
      owner: contract.Owner,
      action: contract.PanelAction
    ): contract.Registration
      checkRegistrable('menu registerPanelAction', owner)
      local captured, callbacks = snapshot.panelAction(action)
      local entry: Entry = {
        owner = owner,
        action = captured,
        panel = callbacks,
        token = token(),
        enabled = captured.enabled,
        disabledReason = captured.disabledReason,
        selected = captured.selected,
        icon = captured.icon,
      }
      return attach('menu registerPanelAction', panels, owner, entry, snapshot.panelState)
    end,
    onChanged = function(_self: contract.Service, owner: contract.Owner, listener: contract.Listener): plugin.Effect
      context:checkOwner(owner)
      listeners.check('menu onChanged', listener)
      return changed:add(owner, listener.run)
    end,
    list = function(_self: contract.Service): { read [number]: contract.Descriptor }
      return listed()
    end,
    listPanel = function(
      _self: contract.Service,
      surface: vocabulary.Surface
    ): { read [number]: contract.PanelDescriptor }
      checkSurface('menu listPanel', surface)
      return listedPanel(surface)
    end,
    invoke = function(_self: contract.Service, id: string, expected: contract.Token?): contract.Result
      local entry = usable(snapshot.id('invoke', id), expected)
      local run = entry and entry.run
      if not entry or not run then
        return { kind = 'unavailable' }
      end
      local failed = label('menu invoke', entry)
      if not protected.call(failed, run) then
        return { kind = 'failed', message = failed .. ': the action callback raised an error' }
      end
      return { kind = 'invoked' }
    end,
    listItems = function(
      _self: contract.Service,
      id: string,
      expected: contract.Token?
    ): { read [number]: contract.ItemDescriptor }
      local entry = usable(snapshot.id('listItems', id), expected)
      local submenu = entry and entry.submenu
      local result: { contract.ItemDescriptor } = {}
      if not entry or not submenu then
        return result
      end
      local listedItems: { snapshot.Item } = {}
      protected.call(label('menu listItems', entry), function(): ()
        listedItems = snapshot.items(submenu())
      end)
      for _, item in listedItems do
        local made = token()
        items[made] = { entry = entry, run = item.run }
        result[#result + 1] = {
          id = item.id,
          label = item.label,
          group = item.group,
          order = item.order,
          trailing = item.trailing,
          token = made,
        }
      end
      return result
    end,
    invokeItem = function(
      _self: contract.Service,
      item: contract.ItemDescriptor,
      origin: contract.Origin
    ): contract.Result
      local found = items[item.token]
      if not found or usable(found.entry.action.id, found.entry.token) ~= found.entry then
        return { kind = 'unavailable' }
      end
      local failed = label('menu invokeItem', found.entry) .. ': item ' .. item.id
      local run = found.run
      local given: contract.Origin = table.freeze { pose = lovr.math.newMat4(origin.pose), close = origin.close }
      if not protected.call(failed, function(): ()
        run(given)
      end) then
        return { kind = 'failed', message = failed .. ': the item callback raised an error' }
      end
      return { kind = 'invoked' }
    end,
    invokePanel = function(
      _self: contract.Service,
      id: string,
      surface: vocabulary.Surface,
      expected: contract.Token?
    ): contract.Result
      local checked = snapshot.id('invokePanel', id)
      checkSurface('menu invokePanel', surface)
      local entry = panels[checked]
      if not entry or not live(panels, entry) or (expected ~= nil and not rawequal(expected, entry.token)) then
        return { kind = 'unavailable' }
      end
      local evaluation = evaluate(entry, surface)
      -- An evaluation can end the registration, as a check that disposes its own action does.
      local run = entry.panel and entry.panel.run
      if not evaluation or not evaluation.enabled or not run or not live(panels, entry) then
        return { kind = 'unavailable' }
      end
      local failed = label('menu invokePanel', entry)
      if not protected.call(failed, function(): ()
        run(surface)
      end) then
        return { kind = 'failed', message = failed .. ': the action callback raised an error' }
      end
      return { kind = 'invoked' }
    end,
    inspect = function(_self: contract.Service): inspection.Snapshot
      local result = changed:inspect 'menu.onChanged'
      for _, row in ipairs(listed()) do
        local entry = globals[row.id]
        result[#result + 1] = inspection.registration('handler', 'menu.register', entry.owner, row.id, true, {
          label = row.label,
          group = row.group,
          enabled = row.enabled,
          disabledReason = row.disabledReason,
          selected = row.selected,
        })
      end
      local rows: { Entry } = liveEntries(panels)
      table.sort(rows, function(first: Entry, second: Entry): boolean
        return precedes(first.action, second.action)
      end)
      for _, entry in rows do
        local action = entry.action
        result[#result + 1] =
          inspection.registration('handler', 'menu.registerPanelAction', entry.owner, action.id, true, {
            label = action.label,
            group = action.group,
            enabled = entry.enabled and entry.disabledReason == nil,
            disabledReason = entry.disabledReason,
          })
      end
      return inspection.snapshot(result)
    end,
  }
end

return plugin.provider<<Config, Settings, Service>> {
  name = 'menu',
  capability = contract.capability,
  build = create,
}
