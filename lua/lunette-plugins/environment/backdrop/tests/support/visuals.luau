-- Registers the control panel's views on a host that keeps only their visuals, so a test draws one view's volume alone.
local testing = require '@testing'
local render = require '@testing/render'
local kinds = require '../../private/visualisation/kinds'
local model = require '../../private/rendering/model'
local scene = require '../../private/visualisation/scene'
local uiHost = require '@lunette-contracts/ui-host'

local fixture = {}

export type Node = {
  theme: { colors: { sunken: { number }, accent: { number } }, radii: { control: number } },
  props: { size: number },
}
export type VolumeDraw = (Pass, uiHost.Volume) -> ()
type Observed = { raw: { number }, frame: any, facing: number?, anchor: number? }
type Sources = {
  history: scene.History,
  observed: Observed,
  palette: { bass: { number }, mid: { number }, treble: { number } },
  sectors: number,
  hold: number,
  miniature: (unknown, model.Frame, number, number?, number) -> (),
}
type Volume = { width: number, height: number, depth: number, opacity: number, scrim: number, pose: Mat4 }
-- What one draw recorded: its calls, and the last value sent to each uniform.
export type Drawn = { calls: { render.Call }, sent: { [string]: any } }
export type Environment = {
  native: testing.Native,
  sources: Sources,
  miniature: { frame: model.Frame?, radius: number?, facing: number?, opacity: number? },
  volume: Volume,
  node: () -> Node,
  visual: (string, Node) -> VolumeDraw,
  -- Draws a volume and returns what that recorded.
  draw: (VolumeDraw) -> Drawn,
  -- The calls that draw something.
  drawn: (Drawn) -> { render.Call },
  effects: { () -> () },
  close: () -> (),
}

-- A frame of one level and balance in every band.
function fixture.frame(level: number, stereo: number, waves: { model.Wave }?): model.Frame
  return {
    spectrum = table.create(model.SPECTRUM_BANDS, level),
    stereo = table.create(model.SPECTRUM_BANDS, stereo),
    waves = waves or {},
  } :: any
end

function fixture.new(): Environment
  local native = testing.native()
  local visuals: { [string]: uiHost.Visual } = {}
  local effects: { () -> () } = {}
  local owner = {
    effect = function(_: unknown, acquire: () -> () -> ()): ()
      local release = acquire()
      table.insert(effects, release)
    end,
  }
  local host = {
    registerKind = function(_: unknown, _: unknown, kind: { name: string }): string
      return kind.name
    end,
    registerVisual = function(_: unknown, _: unknown, name: string, visual: uiHost.Visual): ()
      visuals[name] = visual
    end,
  }
  local miniature: { frame: model.Frame?, radius: number?, facing: number?, opacity: number? } = {}
  local sources: Sources = {
    history = scene.newHistory(),
    observed = { raw = { 0.7 }, frame = fixture.frame(0.5, 0), facing = 0.5, anchor = 0.25 },
    palette = { bass = { 0.1, 0.2, 0.3 }, mid = { 0.4, 0.5, 0.6 }, treble = { 0.7, 0.8, 0.9 } },
    sectors = 12,
    hold = 0.65,
    miniature = function(_: unknown, frame: model.Frame, radius: number, facing: number?, opacity: number): ()
      miniature.frame, miniature.radius, miniature.facing, miniature.opacity = frame, radius, facing, opacity
    end,
  }
  scene.push(sources.history, sources.observed.frame)
  kinds.register(host, owner, sources :: any)
  local volume: Volume = {
    width = 0.8,
    height = 0.2,
    depth = 0.05,
    opacity = 0.6,
    scrim = 0.25,
    pose = lovr.math.newMat4(),
  }
  return {
    native = native,
    sources = sources,
    miniature = miniature,
    volume = volume,
    node = function(): Node
      return {
        theme = { colors = { sunken = {}, accent = { 0.3, 0.4, 0.5, 0.8 } }, radii = { control = 0.01 } },
        props = { size = 0.2 },
      }
    end,
    visual = function(kind: string, node: Node): VolumeDraw
      local found: VolumeDraw? = nil
      visuals['desktop/backdrop/' .. kind](
        node :: any,
        {
          box = function(...: unknown): () end,
          volume = function(_: unknown, _: unknown, spec: uiHost.VolumeSpec): ()
            found = spec.draw
          end,
        } :: any
      )
      return assert(found, 'the view has no volume')
    end,
    draw = function(volumeDraw: VolumeDraw): Drawn
      table.clear(native.events.draw)
      -- The host restores the pass around each volume.
      native.events.pass:push()
      local ok, failure = pcall(volumeDraw, native.events.pass :: any, volume)
      native.events.pass:pop()
      if not ok then
        error(failure, 0)
      end
      local sent: { [string]: any } = {}
      for _, call in native.events.draw do
        if call[1] == 'send' then
          sent[call[2] :: string] = call[3]
        end
      end
      return { calls = table.clone(native.events.draw), sent = sent }
    end,
    drawn = function(result: Drawn): { render.Call }
      local calls: { render.Call } = {}
      for _, call in result.calls do
        if call.draw then
          table.insert(calls, call)
        end
      end
      return calls
    end,
    effects = effects,
    close = function(): ()
      for index = #effects, 1, -1 do
        effects[index]()
      end
      table.clear(effects)
    end,
  }
end

return fixture
