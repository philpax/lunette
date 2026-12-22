-- Delivers physical keys and committed text through the focused route after binding handlers.
local plugin = require '@lunette-plugin'
local focus = require '@lunette-contracts/focus'
local frame = require '@lunette-contracts/frame'
local registrations = require '@lunette-plugins/input/binding-registrations'

return plugin.consumer<<{}, {}>> {
  name = 'desktop/input',
  requires = { focus.capability, frame.capability },
  init = function(context: plugin.Context, _settings: {}): ()
    local frameService: frame.Service = context:require(frame.capability)
    local service: focus.Service = context:require(focus.capability)
    local source = service:newPhysicalSource(context, {
      -- The desktop window's input already reaches the host desktop, and injecting it again would return it to the
      -- window, so a host sink takes captured keys only.
      modifiers = function(domain: 'window' | 'host'): { number }
        local codes = frameService:heldModifiers 'capture'
        if domain == 'window' then
          for _, code in frameService:heldModifiers 'window' do
            if not table.find(codes, code) then
              table.insert(codes, code)
            end
          end
        end
        return codes
      end,
    })
    -- While a monitor mirror holds keyboard focus, the keyboard belongs to the host desktop, whose window manager binds
    -- chords of its own with the lunette modifier.
    registrations.connect(context, 'desktop/input/bindings', {}, {
      yields = {
        keys = function(): boolean
          local sink = service:focusedSink()
          return sink ~= nil and sink.domain == 'host'
        end,
      },
    })
    frameService:onUpdate(context, {
      phase = 'input',
      run = function(_dt: number): ()
        source:settle()
      end,
    })
    frameService:onKey(context, {
      phase = 'delivery',
      run = function(event: frame.HostKeyEvent): boolean?
        local code = event.code
        if code == nil then
          return nil
        end
        local selected = service:focused() ~= nil
        local sink = service:focusedSink()
        if sink and sink.domain == 'host' and event.source == 'window' then
          return true
        end
        local result = source:press { code = code, modifiers = event.modifiers, isRepeat = event.isRepeat }
        return result.kind ~= 'unhandled' or selected
      end,
    })
    frameService:onKeyRelease(context, {
      phase = 'delivery',
      run = function(event: frame.HostKeyRelease): ()
        if event.code then
          source:release(event.code)
        end
      end,
    })
    frameService:onText(context, {
      phase = 'delivery',
      run = function(event: frame.HostTextEvent): boolean?
        local selected = service:focused() ~= nil
        return source:text(event.text).kind ~= 'unhandled' or selected
      end,
    })
  end,
}
