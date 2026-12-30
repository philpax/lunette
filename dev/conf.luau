-- Development state is separate from the shipped desktop's saved arrangement.
function lovr.conf(t: LovrConfiguration)
  t.identity = 'lunette-dev'
  t.saveprecedence = false
  t.headset.backend = 'auto'
  t.headset.overlay = true
  t.window.title = 'lunette development'
  t.window.width = 1280
  t.window.height = 800
  t.window.resizable = true
  -- The capture chord, Super+Shift+Escape, also starts capture, so a session needs no controller to reach the mouse and
  -- keyboard. lunette reads the keyboard while capture is off for this.
  t.lunette = { capture = { listen = true } }
end
