-- A constraint stage, menu actions, and configuration change the shipped desktop's behaviour. Copy the desktop configuration and adjacent Lua files into the directory `lunette --dump-config` wrote, which also holds conf.luau and the .luaurc that `lunette check` and an editor read. The settings are described in docs/users/desktop-configuration.md, and the inserted plugins in docs/plugins/writing-plugins.md.
local desktop = require '@lunette-desktop'
type Window = typeof(require('@lunette').windows()[1])

-- Settings are keyed by entry id and typed by each entry's configuration.
desktop.run {
  settings = {
    -- The A button right-clicks, beside the trigger's left click.
    laser = {
      buttons = {
        { control = 'trigger', button = 'left' },
        { control = 'a', button = 'right' },
      },
    },
    -- Titlebars and every toolkit panel take the accent; the theme keeps it readable.
    theme = { accent = { 0.9, 0.55, 0.65 } },
    ['desktop/decorations'] = { height = 0.045 },
    -- A predicate can match any window property.
    ['desktop/rules'] = {
      rules = {
        {
          match = {
            where = function(window: Window): boolean
              return type(window.title) == 'string' and window.title:lower():find('picture', 1, true) ~= nil
            end,
          },
          properties = { width = 0.6, priority = 20 },
        },
      },
    },
    ['desktop/persistence'] = { file = 'example.state' },
    -- The first session starts with two workspaces. The wrist menu lists and manages them.
    ['desktop/workspaces'] = { names = { 'main', 'side' } },
  },
  patches = {
    -- Carried panels stay level, whatever the hand does.
    { insert = { id = 'upright', definition = require('./upright').definition } },
    { insert = { id = 'hide-windows', definition = require('./hide-windows').definition } },
    { insert = { id = 'save-menu', definition = require('./save-menu').definition } },
    -- Errors are also sent as desktop notifications.
    { insert = { id = 'notify-errors', definition = require('./notify-errors').definition } },
  },
}
