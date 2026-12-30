-- The development desktop adds a demonstration terminal, the UI toolkit's widget gallery, and a performance panel to the
-- shipped desktop.
local desktop = require '@lunette-desktop'
local demoTerminal = require './plugins/demo-terminal'
local uiGallery = require './plugins/ui-gallery'
local perf = require './plugins/perf'
local frameTrace = require './plugins/frame-trace'
local inputProbe = require './plugins/input-probe'

desktop.run {
  settings = {
    -- Keymaps to try the keyboard's keymap dropdown with. The first is the desktop's own.
    keyboard = {
      keymaps = {
        { name = 'Desktop' },
        { name = 'US', layout = 'us' },
        { name = 'Swedish', layout = 'se' },
        { name = 'Japanese', layout = 'jp' },
        { name = 'Dvorak', layout = 'us', variant = 'dvorak' },
      },
    },
  },
  patches = {
    { insert = { id = 'dev/demo-terminal', definition = demoTerminal.definition }, after = 'desktop/adoption' },
    { insert = { id = 'dev/ui-gallery', definition = uiGallery.definition }, after = 'dev/demo-terminal' },
    { insert = { id = 'dev/perf', definition = perf.definition }, after = 'dev/ui-gallery' },
    { insert = { id = 'dev/frame-trace', definition = frameTrace.definition }, after = 'dev/perf' },
    { insert = { id = 'dev/input-probe', definition = inputProbe.definition }, after = 'dev/frame-trace' },
  },
}
