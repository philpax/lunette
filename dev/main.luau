-- The development desktop adds the UI toolkit's widget gallery, a performance panel, and tools that report on the session
-- to the shipped desktop.
local desktop = require '@lunette-desktop'
local uiGallery = require './plugins/ui-gallery'
local perf = require './plugins/perf'
local frameTrace = require './plugins/frame-trace'
local inputProbe = require './plugins/input-probe'

desktop.run {
  settings = {
    -- The terminal that Super+Enter opens.
    ['desktop/launcher'] = { terminal = { 'ghostty', '-e' } },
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
    { insert = { id = 'dev/ui-gallery', definition = uiGallery.definition }, after = 'desktop/adoption' },
    { insert = { id = 'dev/perf', definition = perf.definition }, after = 'dev/ui-gallery' },
    { insert = { id = 'dev/frame-trace', definition = frameTrace.definition }, after = 'dev/perf' },
    { insert = { id = 'dev/input-probe', definition = inputProbe.definition }, after = 'dev/frame-trace' },
  },
}
