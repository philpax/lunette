-- Applies the desktop's workspace policy to native and toolkit panels.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local contract = require '@lunette-contracts/workspaces'
local panels = require '@lunette-contracts/panels'
local history = require '@lunette-contracts/history'
local migration = require '@lunette-contracts/arrangement-migration'
local returningWindows = require '@lunette-contracts/returning-windows'
local vocabulary = require '@lunette-contracts/vocabulary'
local properties = require '@lunette-contracts/panel-properties'
local frame = require '@lunette-contracts/frame'
local listeners = require '@lunette-plugins/registration/listeners'
local logging = require '@lunette-plugins/diagnostics/desktop-logging'
local config = require '@self/config'
local state = require '@self/private/state'
local store = require '@self/private/store'
local visibility = require '@self/private/visibility'
local historyKind = require '@self/private/history'
local migrate = require '@self/private/migrate'
local toolkit = require '@self/private/toolkit'

export type Config = config.Config
export type Settings = config.Settings

type Id = contract.Id
type Workspace = contract.Workspace
type Panel = contract.Panel
type Service = contract.Service
type Membership = state.Membership
type Record = visibility.Record

local PINNED: Membership = table.freeze { pinned = true }
local WINDOW_PROPERTY = vocabulary.WORKSPACE_PROPERTY

local function define(): plugin.Definition<Config>
  return plugin.provider<<Config, Settings, Service>>({
    name = 'desktop/workspaces',
    capability = contract.capability,
    requires = { panels.capability, frame.capability },
    schema = config.schema,
    build = function(context: plugin.Context, settings: Settings): Service
      local native = context:require(panels.capability)
      local current, save = store.open(settings.names)
      local changed = listeners.new<<() -> ()>>(context)
      local live: { [Panel]: Record } = {}
      local bySubject: { [string]: Record } = {}
      local holds: { [Id]: number } = {}
      -- The membership that each carried panel had when its carry began.
      local carries: { [{ [Record]: Membership }]: true } = {}
      -- Adoption can run after this provider comes up during a source reload.
      local returning: { [number]: Id } = {}
      local function reserve(window: lunette.Window): ()
        if not window.dead then
          local kept = window:getProperty(WINDOW_PROPERTY)
          if type(kept) == 'string' and current.workspaces[kept] then
            returning[window.id] = kept
          end
        end
      end
      context:on {
        event = lunette.onWindowOpened,
        run = function(event: lunette.WindowOpenedEvent): ()
          reserve(event.window)
        end,
      }
      for _, window in lunette.windows() do
        reserve(window)
      end
      local bridge: migration.Service? = nil
      local journal: plugin.Connection<history.Service>? = nil
      local serial = 0
      local dirty = true
      local refreshing = false
      local refreshAgain = false

      local function flush(): ()
        if dirty then
          dirty = not save(current)
        end
      end

      local function activeId(): Id
        return state.active(current).id
      end

      local function prune(): ()
        local occupied: { [Id]: boolean } = {}
        for _, record in live do
          if record.value.workspace and record.alive() then
            occupied[record.value.workspace] = true
          end
        end
        for _, entry in current.panels do
          local id = entry.value.workspace
          if id and entry.returns then
            occupied[id] = true
          end
        end
        for _, id in returning do
          occupied[id] = true
        end
        -- A cancelled carry returns its panels, so the workspaces that they came from stay.
        for origins in carries do
          for _, origin in origins do
            if origin.workspace then
              occupied[origin.workspace] = true
            end
          end
        end
        local active = activeId()
        for id, workspace in current.workspaces do
          if id ~= active and not workspace.name and not occupied[id] and not holds[id] then
            state.vanish(current, id)
            for key, entry in current.panels do
              if entry.value.workspace == id then
                current.panels[key] = nil
              end
            end
            dirty = true
          end
        end
      end

      local function remember(record: Record, value: Membership): ()
        record.value = value
        local window = record.window
        if window and not window.dead then
          window:setProperty(WINDOW_PROPERTY, if value.pinned then '*' else value.workspace or '')
        end
        local key = record.key
        if not key then
          return
        end
        local before = current.panels[key]
        if window and not value.pinned then
          if before then
            current.panels[key] = nil
            dirty = true
          end
        elseif not before or before.returns ~= record.returns or not state.equal(before.value, value) then
          current.panels[key] = { value = value, returns = record.returns }
          dirty = true
        end
      end

      -- The workspace that the last settle showed.
      local shown = activeId()
      -- Carried panels change workspace before visibility applies, so a switch never hides them.
      local function follow(): ()
        local left, active = shown, activeId()
        if left == active then
          return
        end
        shown = active
        for origins in carries do
          for record in origins do
            if record.alive() and record.value.workspace == left then
              remember(record, state.member(active))
            end
          end
        end
      end

      local function settle(): ()
        if not context:active() then
          return
        end
        if refreshing then
          refreshAgain = true
          return
        end
        refreshing = true
        repeat
          refreshAgain = false
          follow()
          prune()
          visibility.apply(live, activeId())
        until not refreshAgain
        refreshing = false
        flush()
        changed:each('workspaces: change listener', function(run: () -> ()): ()
          run()
        end)
      end

      local function recordFor(panel: Panel): Record?
        local record = live[panel]
        return if record and record.alive() then record else nil
      end

      local function recordsFor(items: contract.PanelList): ({ Record }?, string?)
        local records: { Record } = {}
        local seen: { [Record]: boolean } = {}
        for _, panel in items do
          local record = recordFor(panel)
          if not record then
            return nil, 'a panel does not participate in workspaces'
          end
          if not seen[record] then
            seen[record] = true
            table.insert(records, record)
          end
        end
        if #records == 0 then
          return nil, 'no panels to change'
        end
        return records, nil
      end

      local function setMany(records: { Record }, value: Membership, label: string, pinnedOnly: boolean?): ()
        local changes: { history.Change } = {}
        for _, record in records do
          local before = record.value
          if (not pinnedOnly or before.pinned) and not state.equal(before, value) then
            remember(record, value)
            table.insert(
              changes,
              history.change(historyKind, { subject = record.subject, before = before, after = value })
            )
          end
        end
        if #changes == 0 then
          return
        end
        local connection = journal
        if connection then
          connection.service:record(connection.owner, { label = label, changes = changes })
        end
        settle()
      end

      local function carry(owner: plugin.Owner, items: contract.PanelList): contract.Carry
        local origins: { [Record]: Membership } = {}
        for _, panel in items do
          local record = recordFor(panel)
          if record and record.value.workspace then
            origins[record] = record.value
          end
        end
        -- A carry that changed nothing ends without a word, because its listeners would lay panels out again.
        local function changedAny(): boolean
          for record, origin in origins do
            if not record.alive() or not state.equal(record.value, origin) then
              return true
            end
          end
          return false
        end
        local function cancel(): ()
          if not carries[origins] then
            return
          end
          carries[origins] = nil
          if not changedAny() then
            return
          end
          for record, origin in origins do
            -- A panel that was sent or pinned meanwhile stays where that put it.
            if record.alive() and bySubject[record.subject] == record and record.value.workspace == activeId() then
              remember(record, state.resolve(current, origin))
            end
          end
          settle()
        end
        local effect = context:acquire(owner, function(): () -> ()
          carries[origins] = true
          return cancel
        end)
        return table.freeze {
          commit = function(_self: contract.Carry, historyKey: string?): ()
            if not carries[origins] then
              return
            end
            carries[origins] = nil
            effect:dispose()
            if not changedAny() then
              return
            end
            local changes: { history.Change } = {}
            for record, origin in origins do
              local value = record.value
              if record.alive() and value.workspace == activeId() and not state.equal(origin, value) then
                table.insert(
                  changes,
                  history.change(historyKind, { subject = record.subject, before = origin, after = value })
                )
              end
            end
            local connection = journal
            if connection and #changes > 0 then
              connection.service:record(connection.owner, {
                label = if #changes == 1 then 'move panel to workspace' else 'move panels to workspace',
                changes = changes,
                coalesce = historyKey,
              })
            end
            settle()
          end,
          cancel = function(_self: contract.Carry): ()
            effect:dispose()
          end,
        }
      end

      local function add(surface: Panel, record: Record, value: Membership): ()
        live[surface] = record
        bySubject[record.subject] = record
        record.opened = state.resolve(current, value)
        remember(record, record.opened)
        settle()
      end

      local function remove(surface: Panel, closed: boolean): ()
        local record = live[surface]
        if not record or not context:active() then
          return
        end
        live[surface], bySubject[record.subject] = nil, nil
        if record.hiding then
          record.hiding:dispose()
          record.hiding = nil
        end
        local key = record.key
        if closed and key and not record.window then
          current.panels[key] = if record.value.pinned then { value = PINNED, returns = false } else nil
          dirty = true
        end
        local connection = journal
        if closed and connection then
          connection.service:close(connection.owner, record.subject)
        end
        settle()
      end

      local function fromDisk(key: string?): state.Saved?
        return if key then current.panels[key] else nil
      end

      local function identity(panel: panels.Panel): string?
        local service = bridge
        local known = if service then service:panelId(panel) else nil
        if known then
          return properties.encodeId(known)
        end
        local presented = if panel.kind == 'window' then panel.source.appId else panel.source.id
        if type(presented) ~= 'string' or presented == '' then
          return nil
        end
        local slot = 1
        while true do
          local candidate = properties.encodeId(
            if panel.kind == 'window'
              then { kind = 'window', appId = presented, slot = slot }
              else { kind = 'monitor', key = presented, slot = slot }
          )
          local used = false
          for _, record in live do
            if record.key == candidate then
              used = true
              break
            end
          end
          if not used then
            return candidate
          end
          slot += 1
        end
      end

      local function addNative(panel: panels.Panel): ()
        if panel.dead or panel.source.dead or panel.workspaceExcluded or live[panel] then
          return
        end
        local key = identity(panel)
        local saved = fromDisk(key)
        local window = if panel.kind == 'window' then panel.source else nil
        local kept = if window then window:getProperty(WINDOW_PROPERTY) else nil
        local value = state.member(activeId())
        if kept == '*' or (kept == nil and saved and saved.value.pinned) then
          value = PINNED
        elseif type(kept) == 'string' then
          value = if kept == '' then state.NONE else state.resolve(current, state.member(kept))
        elseif panel.workspaceTarget then
          value = state.resolve(current, state.member(panel.workspaceTarget))
        elseif saved and (panel.workspaceRestore or saved.legacy) then
          value = state.resolve(current, saved.value)
        end
        if window then
          returning[window.id] = nil
        end
        serial += 1
        add(panel, {
          subject = if window
            then 'workspace/window/' .. window.id
            else 'workspace/' .. (key or 'monitor-live/' .. serial),
          key = key,
          window = window,
          returns = panel.workspaceReturns,
          value = value,
          opened = value,
          alive = function(): boolean
            return not panel.dead and not panel.source.dead
          end,
          hide = function(): plugin.Effect
            return panel:hide(context)
          end,
        }, value)
      end

      context:child(plugin.consumer<<{}, {}>>({
        name = 'workspaces/legacy-arrangement',
        requires = { migration.capability, frame.capability },
        init = function(child: plugin.Context, _settings: {}): ()
          local service = child:require(migration.capability)
          local function run(): ()
            local names = current.migrationNames or {}
            if #names == 0 then
              for _, name in settings.names do
                table.insert(names, name)
              end
            end
            local migrated, reason = service:migrate(
              names,
              function(entries: { migration.LegacyEntry }): (boolean, string?)
                if not current.migrated then
                  migrate.import(current, entries, names)
                  current.migrationNames = names
                  current.migrated = true
                end
                dirty = not save(current)
                return not dirty, 'the workspace store could not be saved'
              end
            )
            if not migrated then
              logging.report('workspace migration: ' .. tostring(reason), 'warn')
            end
          end
          child:effect(function(): () -> ()
            bridge = service
            return function(): ()
              bridge = nil
            end
          end)
          run()
          child:require(frame.capability):onQuit(child, { run = run })
        end,
      }).definition)

      context:child(plugin.consumer<<{}, {}>>({
        name = 'workspaces/history',
        requires = { history.capability },
        init = function(child: plugin.Context, _settings: {}): ()
          local service = child:require(history.capability)
          local applied = false
          service:onChanged(child, {
            run = function(): ()
              if applied then
                applied = false
                settle()
              end
            end,
          })
          service:handle(child, historyKind, {
            check = function(application: history.Application<Membership>): history.Readiness
              local record = bySubject[application.subject]
              if not record or not record.alive() then
                return history.CLOSED
              end
              if not state.equal(record.value, application.from) then
                local id = record.value.workspace
                local workspace = if id and id ~= activeId() then current.workspaces[id] else nil
                if workspace then
                  return history.refused(
                    if workspace.name
                      then `the panel is in workspace '{workspace.name}'`
                      else 'the panel is in an unnamed workspace'
                  )
                end
                return history.refused 'the panel membership has changed'
              end
              local id = application.to.workspace
              if id and not current.workspaces[id] and not table.find(current.vanished, id) then
                return history.refused 'the workspace was deleted'
              end
              return history.READY
            end,
            apply = function(application: history.Application<Membership>, _settled: history.Settled<Membership>): ()
              local id = application.to.workspace
              if id and not current.workspaces[id] then
                assert(state.revive(current, id), 'the workspace was deleted')
                dirty = true
              end
              remember(assert(bySubject[application.subject]), application.to)
              applied = true
            end,
          })
          child:effect(function(): () -> ()
            journal = { service = service, owner = child }
            return function(): ()
              journal = nil
            end
          end)
        end,
      }).definition)

      -- A recognised window goes back to its workspace unless the user moved it since it opened.
      context:child(plugin.consumer<<{}, {}>>({
        name = 'workspaces/returning-windows',
        requires = { returningWindows.capability },
        init = function(child: plugin.Context, _settings: {}): ()
          child:require(returningWindows.capability):onChanged(child, {
            run = function(change: returningWindows.Change): ()
              local record = recordFor(change.panel)
              if not record then
                return
              end
              record.key = nil
              local key = identity(change.panel)
              record.key = key
              local value = record.value
              if state.equal(value, record.opened) then
                local saved = fromDisk(key)
                local kept = change.workspace
                if change.recognised and kept == '*' then
                  value = PINNED
                elseif change.recognised and kept and state.revive(current, kept) then
                  value = state.member(kept)
                  dirty = true
                elseif not change.recognised and saved and saved.value.pinned then
                  value = PINNED
                elseif value.pinned then
                  value = state.member(activeId())
                end
                record.opened = value
              end
              remember(record, value)
              settle()
            end,
          })
        end,
      }).definition)

      toolkit.attach(context, {
        active = activeId,
        saved = fromDisk,
        added = add,
        removed = remove,
        opened = function(surface: Panel): ()
          local record = live[surface]
          if record and record.alive() and not record.value.pinned then
            local desired = state.member(activeId())
            if not state.equal(record.value, desired) then
              remember(record, desired)
              settle()
            end
          end
        end,
      })

      context:on {
        event = lunette.onWindowClosed,
        run = function(event: lunette.WindowClosedEvent): ()
          local id = event.window.id
          local reserved = returning[id] ~= nil
          returning[id] = nil
          local closed: { Panel } = {}
          for surface, record in live do
            if record.window and record.window.id == id then
              table.insert(closed, surface)
            end
          end
          for _, surface in closed do
            remove(surface, true)
          end
          if reserved and #closed == 0 then
            settle()
          end
        end,
      }
      native:onAdded(context, { run = addNative })
      native:onRemoved(context, {
        run = function(panel: panels.Panel): ()
          remove(panel, panel.explicitlyRemoved or panel.source.dead)
        end,
      })
      -- The provider can restart with panels still registered. Populate the whole set before pruning.
      refreshing = true
      for _, panel in native:all() do
        addNative(panel)
      end
      refreshing = false
      settle()
      context:require(frame.capability):onQuit(context, { run = flush })

      local function missing(id: Id): string
        return 'no workspace has id ' .. tostring(id)
      end

      local function deletionTarget(id: Id): Workspace?
        if not current.workspaces[id] or #current.recent <= 1 then
          return nil
        end
        return current.workspaces[current.recent[if id == activeId() then #current.recent - 1 else #current.recent]]
      end

      local function assignMany(items: contract.PanelList, id: Id?): (boolean, string?)
        if id ~= nil and not current.workspaces[id] then
          return false, missing(id)
        end
        local records, reason = recordsFor(items)
        if not records then
          return false, reason
        end
        setMany(
          records,
          if id then state.member(id) else state.NONE,
          if #records == 1 then 'move panel to workspace' else 'move panels to workspace'
        )
        return true, nil
      end

      local function pinMany(items: contract.PanelList, pinned: boolean): (boolean, string?)
        local records, reason = recordsFor(items)
        if not records then
          return false, reason
        end
        local action = if pinned then 'pin' else 'unpin'
        setMany(
          records,
          if pinned then PINNED else state.member(activeId()),
          if #records == 1 then action .. ' panel' else action .. ' panels',
          not pinned
        )
        return true, nil
      end

      local service: Service = {
        list = function(_self: Service): { Workspace }
          local result: { Workspace } = {}
          for _, workspace in current.workspaces do
            table.insert(result, workspace)
          end
          return result
        end,
        active = function(_self: Service): Workspace
          return state.active(current)
        end,
        activate = function(_self: Service, id: Id): (boolean, string?)
          if not current.workspaces[id] then
            return false, missing(id)
          end
          if id ~= activeId() then
            state.activate(current, id)
            dirty = true
            settle()
          end
          return true, nil
        end,
        create = function(_self: Service): Workspace
          local workspace = state.add(current)
          state.activate(current, workspace.id)
          dirty = true
          settle()
          return workspace
        end,
        rename = function(_self: Service, id: Id, name: string): (boolean, string?)
          local workspace = current.workspaces[id]
          if not workspace then
            return false, missing(id)
          elseif type(name) ~= 'string' or name == '' then
            return false, 'a workspace name is non-empty'
          elseif name == workspace.name then
            return true, nil
          end
          for _, other in current.workspaces do
            if other.name == name then
              return false, 'that workspace name is in use'
            end
          end
          current.workspaces[id] = table.freeze { id = id, name = name }
          dirty = true
          settle()
          return true, nil
        end,
        deletionTarget = function(_self: Service, id: Id): Workspace?
          return deletionTarget(id)
        end,
        delete = function(_self: Service, id: Id): (boolean, string?)
          if not current.workspaces[id] then
            return false, missing(id)
          end
          local destination = deletionTarget(id)
          if not destination then
            return false, 'the last workspace cannot be deleted'
          end
          state.remove(current, id)
          local target = state.member(destination.id)
          for _, record in live do
            if record.value.workspace == id then
              remember(record, target)
            end
          end
          for key, entry in current.panels do
            if entry.value.workspace == id then
              current.panels[key] = { value = target, returns = entry.returns, legacy = entry.legacy }
            end
          end
          dirty = true
          settle()
          return true, nil
        end,
        members = function(_self: Service, id: Id): { Panel }
          local result: { Panel } = {}
          for panel, record in live do
            if record.alive() and record.value.workspace == id then
              table.insert(result, panel)
            end
          end
          return result
        end,
        memberships = function(_self: Service, panel: Panel): contract.Memberships
          local record = recordFor(panel)
          local id = if record then record.value.workspace else nil
          return if id then { [id] = true } else {}
        end,
        pinned = function(_self: Service): { Panel }
          local result: { Panel } = {}
          for panel, record in live do
            if record.alive() and record.value.pinned then
              table.insert(result, panel)
            end
          end
          return result
        end,
        isPinned = function(_self: Service, panel: Panel): boolean
          local record = recordFor(panel)
          return record ~= nil and record.value.pinned
        end,
        canAssign = function(_self: Service, panel: Panel): boolean
          return recordFor(panel) ~= nil
        end,
        assign = function(_self: Service, panel: Panel, id: Id?): (boolean, string?)
          return assignMany({ panel }, id)
        end,
        assignMany = function(_self: Service, items: contract.PanelList, id: Id?): (boolean, string?)
          return assignMany(items, id)
        end,
        assignToNew = function(_self: Service, items: contract.PanelList): (Workspace?, string?)
          local records, reason = recordsFor(items)
          if not records then
            return nil, reason
          end
          local workspace = state.add(current)
          dirty = true
          setMany(
            records,
            state.member(workspace.id),
            if #records == 1 then 'move panel to workspace' else 'move panels to workspace'
          )
          return workspace, nil
        end,
        setPinnedMany = function(_self: Service, items: contract.PanelList, pinned: boolean): (boolean, string?)
          return pinMany(items, pinned)
        end,
        pin = function(_self: Service, panel: Panel): (boolean, string?)
          return pinMany({ panel }, true)
        end,
        unpin = function(_self: Service, panel: Panel): (boolean, string?)
          return pinMany({ panel }, false)
        end,
        carry = function(_self: Service, owner: plugin.Owner, items: contract.PanelList): contract.Carry
          return carry(owner, items)
        end,
        hold = function(_self: Service, owner: plugin.Owner, id: Id): plugin.Effect
          assert(current.workspaces[id], missing(id))
          return context:acquire(owner, function(): () -> ()
            holds[id] = (holds[id] or 0) + 1
            return function(): ()
              local count = holds[id]
              holds[id] = if count > 1 then count - 1 else nil
              settle()
            end
          end)
        end,
        onChanged = function(_self: Service, owner: plugin.Owner, listener: contract.Listener): plugin.Effect
          listeners.check('workspaces onChanged', listener)
          return changed:add(owner, listener.run)
        end,
      }
      return service
    end,
  }).definition
end

return { definition = define }
