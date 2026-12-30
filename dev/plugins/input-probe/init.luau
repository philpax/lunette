-- Reports where the keyboard goes, for a developer who asks the running session with
-- `lunctl 'return lunetteInputProbe()'`: what lies under the mouse cursor, what has focus, and how far key presses get.
-- It counts presses and never records which keys they were.
local plugin = require '@lunette-plugin'
local focusContract = require '@lunette-contracts/focus'
local frame = require '@lunette-contracts/frame'
local interaction = require '@lunette-contracts/interaction'

type SessionGlobals = { lunetteInputProbe: (() -> string)? }

local sessionGlobals = _G :: SessionGlobals

local KEPT = 60

return plugin.consumer<<{}, {}>> {
  name = 'dev/input-probe',
  requires = { focusContract.capability, frame.capability, interaction.capability },
  init = function(context: plugin.Context, _settings: {}): ()
    local focus: focusContract.Service = context:require(focusContract.capability)
    local frames: frame.Service = context:require(frame.capability)
    local pointing: interaction.Service = context:require(interaction.capability)
    local presses, delivered = 0, 0
    local lines: { string } = {}
    local last = ''

    local function state(): string
      local under = pointing:under 'mouse'
      local pointer = pointing:pointerOf 'mouse'
      local sink, target, surface = focus:focusedSink(), focus:focused(), focus:focusedSurface()
      local over = if under then `{under.part}:{tostring(under.surface.kind)}` else 'nothing'
      local held = if sink
        then `{sink.domain}:{tostring(sink.id)}:dead={tostring(sink.dead)}`
        elseif surface then `local:{tostring(surface.kind)}`
        elseif target then 'local'
        else 'nobody'
      local flags = `typing={tostring(frames:isTyping())} session={tostring(pointer ~= nil and pointer.session ~= nil)}`
      return `over={over} focus={held} {flags} pressed={presses} delivered={delivered}`
    end

    frames:onKey(context, {
      phase = 'binding',
      order = -1000000,
      run = function(event: frame.HostKeyEvent): boolean?
        presses += if event.isRepeat then 0 else 1
        return nil
      end,
    })
    frames:onKey(context, {
      phase = 'delivery',
      order = -1000000,
      run = function(event: frame.HostKeyEvent): boolean?
        delivered += if event.isRepeat then 0 else 1
        return nil
      end,
    })
    frames:onUpdate(context, {
      phase = 'overlay',
      order = 1000000,
      run = function(_dt: number): ()
        local line = state()
        if line ~= last then
          last = line
          table.insert(lines, string.format('%.2f %s', lovr.timer.getTime(), line))
          if #lines > KEPT then
            table.remove(lines, 1)
          end
        end
      end,
    })
    context:effect(function(): () -> ()
      sessionGlobals.lunetteInputProbe = function(): string
        return table.concat(lines, '\n') .. `\nnow {string.format('%.2f', lovr.timer.getTime())} {state()}`
      end
      return function(): ()
        sessionGlobals.lunetteInputProbe = nil
      end
    end)
  end,
}
