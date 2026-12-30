-- This directory is the default configuration when no user configuration exists.

function lovr.conf(t: LovrConfiguration)
  t.identity = 'lunette'

  -- Save-directory precedence can shadow packaged modules and `main.luau` across sessions. Disabling it keeps the directory readable without overriding packaged files.
  t.saveprecedence = false

  t.headset.backend = 'auto'
  t.headset.overlay = true

  -- LÖVR opens a desktop window when this configuration supplies a window table. Set `t.window` to nil to disable it.
  t.window.title = 'lunette'
  t.window.width = 1280
  t.window.height = 800
  t.window.resizable = true

  t.lunette = {
    capture = {
      -- Holding these keys together always ends host input capture, so it is the emergency release. The native layer
      -- reads them at startup, so no plugin can rebind them. Name LÖVR keys; a modifier stands for either side.
      chord = { 'lgui', 'lshift', 'escape' },

      -- On, the chord also starts capture, so the mouse and keyboard need no controller to begin with. lunette then reads
      -- the host's keyboard while capture is off, only to see the chord: no plugin receives those keys. Off, it opens no
      -- input device until capture is started from a panel, the wrist menu, or `lunctl 'lunette.startInputCapture()'`.
      -- The desktop portal gives lunette no keys beforehand, so there the chord only ends capture either way.
      listen = true,
    },
  }
end
