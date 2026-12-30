-- Presents workspace creation, naming, ordering, and deletion in a panel outside workspaces.
local plugin = require '@lunette-plugin'
local frame = require '@lunette-contracts/frame'
local uiComponents = require '@lunette-contracts/ui-components'
local uiHost = require '@lunette-contracts/ui-host'
local workspaces = require '@lunette-contracts/workspaces'
local ui = require '@lunette-plugins/ui/react'

local management = {}
local WIDTH, HEIGHT, ROW_HEIGHT = 0.48, 0.6, 0.038

export type Options = {
  read list: () -> { workspaces.Workspace },
  read move: (workspaces.Id, number) -> boolean,
}

export type Management = {
  read open: (workspaces.Id?) -> (),
  read refresh: () -> (),
}

type Editor =
  { read kind: 'list' }
  | { read kind: 'name', read id: workspaces.Id, read value: string }
  | { read kind: 'delete', read id: workspaces.Id, read target: workspaces.Id, read destination: string }

type Snapshot = {
  read rows: { workspaces.Workspace },
  read active: workspaces.Id,
  read selected: workspaces.Id?,
  read deletionTarget: workspaces.Workspace?,
}

type ViewProps = {
  read snapshot: ui.Store<Snapshot>,
  read editor: ui.WritableStore<Editor>,
  read failure: ui.Store<string?>,
  read field: uiHost.Ref,
  read choose: (workspaces.Id) -> (),
  read create: () -> (),
  read move: (workspaces.Id, number) -> (),
  read name: (workspaces.Workspace) -> (),
  read rename: (workspaces.Id, string) -> (),
  read delete: (workspaces.Id, workspaces.Workspace) -> (),
  read confirm: (workspaces.Id, workspaces.Id, string) -> (),
  read cancel: () -> (),
  read close: () -> (),
}

function management.label(workspace: workspaces.Workspace): string
  return workspace.name or `Unnamed workspace ({workspace.id})`
end

local View = ui.component('WorkspaceManagement', function(props: ViewProps): ui.Child
  local c = ui.useComponents()
  local snapshot, editor, failure = ui.useStore(props.snapshot), ui.useStore(props.editor), ui.useStore(props.failure)
  local function controls(): ui.Child
    if editor.kind == 'name' then
      local id, currentName = editor.id, editor.value
      return c.Column {
        key = 'editor',
        gap = 'sm',
        c.TextField {
          key = 'name',
          ref = props.field,
          value = currentName,
          placeholder = 'Workspace name',
          onChange = function(value: string): ()
            props.editor:set { kind = 'name', id = id, value = value }
          end,
          onSubmit = function(value: string): ()
            props.rename(id, value)
          end,
          onCancel = function(_value: string): ()
            props.cancel()
          end,
        },
        c.Row {
          key = 'buttons',
          gap = 'sm',
          c.Button {
            key = 'save',
            label = 'Save name',
            variant = 'primary',
            onActivate = function(): ()
              props.rename(id, currentName)
            end,
          },
          c.Button { key = 'cancel', label = 'Cancel', onActivate = props.cancel },
        },
      }
    elseif editor.kind == 'delete' then
      local id, target, destination = editor.id, editor.target, editor.destination
      return c.Column {
        key = 'confirmation',
        gap = 'sm',
        c.Text { key = 'destination', text = `Delete this workspace? Its panels move to {destination}.` },
        c.Row {
          key = 'buttons',
          gap = 'sm',
          c.Button {
            key = 'confirm',
            label = 'Delete workspace',
            variant = 'danger',
            onActivate = function(): ()
              props.confirm(id, target, destination)
            end,
          },
          c.Button { key = 'cancel', label = 'Cancel', onActivate = props.cancel },
        },
      }
    end

    local position, selected = 0, nil :: workspaces.Workspace?
    for index, workspace in snapshot.rows do
      if workspace.id == snapshot.selected then
        position, selected = index, workspace
        break
      end
    end
    if not selected then
      return nil
    end
    local workspace, target = selected, snapshot.deletionTarget
    return c.Column {
      key = 'actions',
      gap = 'sm',
      c.Row {
        key = 'buttons',
        gap = 'sm',
        c.Button {
          key = 'rename',
          label = 'Rename',
          onActivate = function(): ()
            props.name(workspace)
          end,
        },
        c.Button {
          key = 'earlier',
          label = 'Move up',
          disabledReason = if position > 1 then nil else 'Already first.',
          onActivate = function(): ()
            props.move(workspace.id, -1)
          end,
        },
        c.Button {
          key = 'later',
          label = 'Move down',
          disabledReason = if position < #snapshot.rows then nil else 'Already last.',
          onActivate = function(): ()
            props.move(workspace.id, 1)
          end,
        },
      },
      c.Button {
        key = 'delete',
        label = 'Delete',
        disabledReason = if target then nil else 'The last workspace cannot be deleted.',
        onActivate = if target
          then function(): ()
            props.delete(workspace.id, target)
          end
          else nil,
      },
    }
  end

  return c.Panel {
    title = 'Manage workspaces',
    height = 0,
    onClose = props.close,
    c.Column {
      key = 'body',
      height = 0,
      grow = 1,
      padding = 'md',
      gap = 'sm',
      c.Button { key = 'create', label = 'New workspace', onActivate = props.create },
      -- The keyboard opens below the panel, so the name field and its buttons stay at the top.
      if editor.kind == 'name' then controls() else nil,
      c.ScrollView {
        key = 'workspaces',
        grow = 1,
        count = #snapshot.rows,
        rowHeight = ROW_HEIGHT,
        renderItem = function(index: number): uiHost.Child
          local workspace = snapshot.rows[index]
          return c.ListRow {
            key = uiHost.keyOf(workspace.id),
            title = management.label(workspace),
            selected = workspace.id == snapshot.selected,
            trailing = if workspace.id == snapshot.active then 'Active' else nil,
            onActivate = function(): ()
              props.choose(workspace.id)
            end,
          }
        end,
      },
      if editor.kind ~= 'name' then controls() else nil,
      if failure then c.Text { key = 'failure', text = failure, color = 'muted' } else nil,
    },
  }
end)

function management.attach(context: plugin.Context, service: workspaces.Service, options: Options): Management
  local host = context:require(uiHost.capability)
  local components = context:require(uiComponents.capability)
  local frames = context:require(frame.capability)
  local field: uiHost.Ref = { current = nil }
  local snapshot = ui.store<<Snapshot>> { rows = {}, active = service:active().id }
  local editor = ui.store<<Editor>> { kind = 'list' }
  local failure = ui.store(nil :: string?)
  local selected: workspaces.Id? = nil
  local shown: uiHost.Panel? = nil
  local focusPending = false
  -- Whether the panel takes the keys itself once no name is being edited, so Escape closes it.
  local keysPending = false

  local function refresh(): ()
    local active = service:active().id
    local rows = options.list()
    local found = false
    for _, workspace in rows do
      if workspace.id == selected then
        found = true
        break
      end
    end
    if not found then
      selected = active
      editor:set { kind = 'list' }
      focusPending = false
    end
    snapshot:set {
      rows = rows,
      active = active,
      selected = selected,
      deletionTarget = service:deletionTarget(selected or active),
    }
  end

  local function cancel(): ()
    -- The name field goes with its focus, so the panel keeps the keys in its place.
    keysPending = keysPending or editor:get().kind == 'name'
    editor:set { kind = 'list' }
    failure:set(nil)
    focusPending = false
  end

  local function name(workspace: workspaces.Workspace): ()
    failure:set(nil)
    editor:set { kind = 'name', id = workspace.id, value = workspace.name or '' }
    focusPending = true
  end

  local function close(): ()
    local panel = shown
    shown = nil
    cancel()
    keysPending = false
    if panel and not panel.dead then
      panel:destroy()
    end
  end

  local function delete(id: workspaces.Id, target: workspaces.Workspace): ()
    failure:set(nil)
    editor:set { kind = 'delete', id = id, target = target.id, destination = management.label(target) }
  end

  local props: ViewProps = {
    snapshot = snapshot,
    editor = editor,
    failure = failure,
    field = field,
    choose = function(id: workspaces.Id): ()
      selected = id
      cancel()
      refresh()
    end,
    create = function(): ()
      local workspace = service:create()
      selected = workspace.id
      refresh()
      name(workspace)
    end,
    move = function(id: workspaces.Id, delta: number): ()
      options.move(id, delta)
    end,
    name = name,
    rename = function(id: workspaces.Id, value: string): ()
      local trimmed = string.match(value, '^%s*(.-)%s*$') or ''
      if trimmed == '' then
        failure:set 'Enter a workspace name.'
        return
      end
      local ok, reason = service:rename(id, trimmed)
      if ok then
        cancel()
      else
        failure:set(reason or 'The workspace could not be renamed.')
      end
    end,
    delete = delete,
    confirm = function(id: workspaces.Id, target: workspaces.Id, destination: string): ()
      local current = service:deletionTarget(id)
      if not current then
        cancel()
        refresh()
        failure:set 'The workspace cannot be deleted.'
        return
      elseif current.id ~= target or management.label(current) ~= destination then
        -- An activation can change the destination while the confirmation is open.
        delete(id, current)
        failure:set 'The destination changed. Confirm the new destination.'
        return
      end
      local ok, reason = service:delete(id)
      if ok then
        cancel()
      else
        failure:set(reason or 'The workspace could not be deleted.')
      end
    end,
    cancel = cancel,
    close = close,
  }

  frames:onUpdate(context, {
    phase = 'scene',
    order = 3,
    run = function(_dt: number): ()
      local node = field.current
      if focusPending and node and not node.dead then
        focusPending = not node:focus()
      elseif keysPending and shown and editor:get().kind ~= 'name' then
        keysPending = not shown:takeKeys()
      end
    end,
  })

  return table.freeze {
    refresh = refresh,
    open = function(id: workspaces.Id?): ()
      local current = shown
      if not current or current.dead then
        current = host:newPanel(context, {
          name = 'desktop/workspace-menu/manage',
          workspaceExcluded = true,
          essential = true,
          grabbable = true,
          width = WIDTH,
          height = HEIGHT,
          onDismiss = close,
        })
        current:setPlacementKey(nil)
        shown = current
        ui.mount(current, View(props), { components = components, owner = context })
      end
      selected = id or service:active().id
      cancel()
      keysPending = true
      refresh()
      if id then
        for _, workspace in options.list() do
          if workspace.id == id then
            name(workspace)
            break
          end
        end
      end
    end,
  }
end

return management
