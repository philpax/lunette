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

      -- Off, lunette opens no input device until capture is started, from the wrist menu or with
      -- `lunctl 'lunette.startInputCapture()'`. On, it reads the keyboard all the time, so the chord starts capture too.
      listen = false,
    },
  }
end
