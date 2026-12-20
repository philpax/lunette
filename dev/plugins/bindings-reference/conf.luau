-- The reference run's configuration: the shipped conf.luau, which the run copies beside this file as
-- shipped-conf.luau, with a save directory of its own and with the modules that need a display, an XR runtime, or a
-- sound device off, so the run needs none of them. The shipped configuration still sets the capture toggle that the
-- reference lists.

lovr.filesystem.load 'shipped-conf.luau'()
local shipped = assert(lovr.conf, 'bindings reference: shipped-conf.luau defines no lovr.conf')

function lovr.conf(t: LovrConfiguration)
  shipped(t)
  -- dev/tools/bindings_reference.py reads the reference from this identity's save directory.
  t.identity = 'lunette-bindings-reference'
  t.window = nil
  t.modules.audio = false
  t.modules.graphics = false
  t.modules.headset = false
  -- The run's deadline measures frame time.
  t.modules.timer = true
end
