-- Boots the UI host with pointing through the fake XR boundary and a test consumer that owns one panel.
local adapter = require '@lunette-plugin/adapter'
local uiHost = require '@lunette-contracts/ui-host'
local uiComponents = require '@lunette-contracts/ui-components'
local vrUi = require '@testing/vr-ui'
local native = require '@testing/native'
local store = require '@lunette-plugins/session/workspace-frame-store'

local fixture = {}

export type State = {
  fixture: vrUi.Fixture,
  service: uiHost.Service,
  owner: adapter.Context,
  panel: uiHost.Panel,
  -- The standard kinds' constructors, when the standard kinds were loaded.
  components: uiComponents.Service?,
  -- The element the panel's root mount point submits on its next render.
  element: uiHost.Element?,
  -- The workspace frame the panels are posed in, which aiming converts their poses through.
  workspaceFrame: Mat4,
}

export type Options = {
  width: number?,
  height: number?,
  size: ('fixed' | 'content')?,
  setup: ((uiHost.Service, adapter.Context) -> ())?,
  -- Loads the standard kinds, whose bundled fonts the fake filesystem reads from the repository.
  standard: boolean?,
  -- Leaves the laser's trigger lock on, so a control drags only if the laser leaves the ray live for it.
  triggerLock: boolean?,
  -- Further plugin definitions to load after the standard kinds, such as the notifications provider, each a
  -- definition or a table of a definition and its config.
  plugins: { any }?,
  -- The workspace frame the host starts in, as the last persisted frame. The default frame is the identity.
  workspaceFrame: Mat4?,
  -- The UI host's configuration.
  config: any?,
}

function fixture.boot(options: Options?): State
  options = options or {}
  local fake = native.new()
  local frame = lovr.math.newMat4(options.workspaceFrame or lovr.math.mat4())
  if options.workspaceFrame then
    store.write(frame, store.EYE_HEIGHT)
  end
  local running = vrUi.boot({
    'theme',
    'frame',
    'surfaces',
    'drops',
    'focus',
    'interaction',
    'desktop/grab',
    {
      id = 'laser',
      definition = require('@lunette-plugins/input/laser').definition,
      config = {
        filter = { enabled = false },
        gain = { enabled = false },
        triggerLock = { enabled = options.triggerLock == true },
      },
    },
    'desktop/pointing',
    { id = 'ui-host', definition = require('@lunette-plugins/ui/host').definition, config = options.config },
  }, { native = fake })
  local state: State = { fixture = running, workspaceFrame = frame } :: any
  local session = assert(running.session)
  local requires: { any } = { uiHost.capability }
  if options.standard then
    session:use(require('@lunette-plugins/ui/standard').definition, {})
    table.insert(requires, uiComponents.capability)
  end
  for _, entry in options.plugins or {} do
    if entry.definition and entry.config then
      session:use(entry.definition, entry.config)
    else
      session:use(entry, {})
    end
  end
  session:use(
    adapter.define {
      name = 'testing/ui-host-consumer',
      requires = requires,
      init = function(context: adapter.Context)
        state.owner = context
        state.service = context:require(uiHost.capability)
        if options.standard then
          state.components = context:require(uiComponents.capability)
        end
        if options.setup then
          options.setup(state.service, context)
        end
        state.panel = state.service:newPanel(context, {
          name = 'host-test',
          pose = lovr.math.newMat4():translate(0, 1.5, -1),
          width = options.width,
          height = options.height,
          size = options.size,
        })
        state.panel.root:bind {
          render = function()
            state.panel.root:submit(state.element)
          end,
        }
      end,
    },
    {}
  )
  return state
end

-- A column, a fixed-size leaf, a swatch that draws a box, a text label, a pressable box, and a composite counter.
function fixture.registerKinds(service: uiHost.Service, owner: any, log: { string }): ()
  service:registerKind(owner, {
    name = 'test/swatch',
    layout = {
      kind = 'container',
      style = function(): lunette.LayoutStyle
        return { width = 0.02, height = 0.02 }
      end,
    },
    visuals = { 'test/swatch' },
  })
  service:registerVisual(owner, 'test/swatch', function(node: uiHost.Node, draw: uiHost.Draw)
    draw:box(nil, { fill = node.theme.colors.raised })
  end)
  service:registerKind(owner, {
    name = 'test/column',
    layout = {
      kind = 'container',
      style = function(props: uiHost.Props): lunette.LayoutStyle
        return { flexDirection = 'column', padding = props.padding or 0, gap = props.gap or 0 }
      end,
    },
  })
  service:registerKind(owner, {
    name = 'test/leaf',
    layout = {
      kind = 'container',
      style = function(props: uiHost.Props): lunette.LayoutStyle
        return { width = props.width, height = props.height }
      end,
    },
  })
  service:registerKind(owner, {
    name = 'test/text',
    layout = {
      kind = 'text',
      text = function(props: uiHost.Props): string
        return props.text
      end,
      textStyle = function(_props: uiHost.Props, theme: uiHost.Theme): lunette.LayoutTextStyle
        local body = theme.type.body
        return { family = body.family, size = body.size, weight = body.weight }
      end,
    },
  })
  service:registerKind(owner, {
    name = 'test/button',
    layout = {
      kind = 'container',
      style = function(): lunette.LayoutStyle
        return { padding = 0.004 }
      end,
    },
    response = { lift = true, travel = true },
    elevation = 'raised',
    event = function(node: uiHost.Node, event: uiHost.Event, base: (uiHost.Node, uiHost.Event) -> ())
      table.insert(log, `{node.key or '?'}:{event.kind}`)
      if event.kind == 'activate' then
        node:emit 'onActivate'
      elseif event.kind ~= 'hover-enter' and event.kind ~= 'hover-leave' then
        base(node, event)
      end
    end,
  })
  service:registerKind(owner, {
    name = 'test/counter',
    state = { count = 0 },
    expand = function(
      _props: uiHost.Props,
      _children: { read [number]: uiHost.Element },
      state: { read [string]: any },
      actions: uiHost.Actions
    ): uiHost.Child
      return {
        uiHost.element('test/button', {
          key = 'increment',
          onActivate = function()
            actions.setState(function(current: { read [string]: any }): { [string]: any }
              return { count = current.count + 1 }
            end)
          end,
          uiHost.element('test/text', { key = 'label', text = `count {state.count}` }),
        }),
      }
    end,
  })
end

-- Submits an element at the next commit and runs a frame.
function fixture.show(state: State, element: uiHost.Element?): ()
  state.element = element
  state.panel.root:schedule()
  state.fixture:step()
end

function fixture.geometry(state: State): vrUi.Geometry
  local width, height = state.panel:size()
  return {
    pose = lovr.math.newMat4(state.workspaceFrame):mul(state.panel:pose()),
    width = width,
    height = height,
    logicalWidth = width,
    logicalHeight = height,
    visible = true,
  }
end

-- The panel's surface as the interaction service sees it, for tests that deliver pointer events directly.
function fixture.surface(state: State): any
  local surfaces = require '@lunette-contracts/surfaces'
  local observed = assert(state.fixture.session):observe(surfaces.capability)
  for _, surface in assert(observed.service):all() do
    if surface.width == (state.panel:size()) then
      return surface
    end
  end
  error 'the panel offers no surface'
end

-- A stand-in pointer for direct surface events. It has no actuator.
function fixture.pointer(): any
  return {
    vibrate = function(): boolean
      return false
    end,
  }
end

-- A geometry centred on a node, for aiming at it wherever its panel is, including an overlay, in the default frame.
function fixture.nodeGeometry(node: uiHost.Node): any
  return { pose = node:pose(), width = 1, height = 1, logicalWidth = 1, logicalHeight = 1, visible = true }
end

-- Clicks the centre of the node at the key path.
function fixture.click(state: State, path: string): ()
  local node = assert(state.panel:find(path), `no node at {path}`)
  local geometry = fixture.nodeGeometry(node)
  geometry.pose = lovr.math.newMat4(state.workspaceFrame):mul(geometry.pose)
  state.fixture:click(geometry, 0.5, 0.5)
end

return fixture
