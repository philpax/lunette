-- Starts the shipped desktop with one observer for the files that save settings and the files that start from a saved
-- one. The desktop starts once per Lua state, so each file starts it once and its cases share that start.
local testing = require '@testing'
local adapter = require '@lunette-plugin/adapter'
local desktop = require '@lunette-desktop'
local menuContract = require '@lunette-contracts/menu'
local panelsContract = require '@lunette-contracts/panels'
local surfacesContract = require '@lunette-contracts/surfaces'
local themeContract = require '@lunette-contracts/theme'
local uiHost = require '@lunette-contracts/ui-host'

local savedState = {}

export type Started = {
  read native: testing.Native,
  read menus: menuContract.Service,
  read mirrors: panelsContract.Service,
  read surfaces: surfacesContract.Service,
  read theme: themeContract.Service,
  -- The observer's context, which owns what the observer opens.
  read owner: adapter.Context,
  -- The toolkit panels the observer opened, by name.
  read panels: { [string]: uiHost.Panel },
}

-- Starts the desktop with a dark theme configured and one panel per name, a metre and a bit apart, in front of the head.
function savedState.start(native: testing.Native, panelNames: { string }): Started
  local menus: menuContract.Service? = nil
  local mirrors: panelsContract.Service? = nil
  local surfaces: surfacesContract.Service? = nil
  local theme: themeContract.Service? = nil
  local owner: adapter.Context? = nil
  local panels: { [string]: uiHost.Panel } = {}
  local observer = adapter.define {
    name = 'saved-state-observer',
    requires = {
      menuContract.capability,
      panelsContract.capability,
      surfacesContract.capability,
      themeContract.capability,
      uiHost.capability,
    },
    init = function(context: adapter.Context)
      menus = context:require(menuContract.capability)
      mirrors = context:require(panelsContract.capability)
      surfaces = context:require(surfacesContract.capability)
      theme = context:require(themeContract.capability)
      owner = context
      for index, name in panelNames do
        panels[name] = context:require(uiHost.capability):newPanel(context, {
          name = name,
          width = 0.3,
          height = 0.2,
          pose = lovr.math.newMat4():translate(1.2 * (index - 1), 1.4, -0.8),
        })
      end
    end,
  }
  desktop.run {
    settings = { theme = { mode = 'dark' } },
    patches = { { insert = { id = 'saved-state-observer', definition = observer } } },
  }
  lovr.load()
  lovr.update(0.016)
  return {
    native = native,
    menus = assert(menus, 'the observer sees the menu'),
    mirrors = assert(mirrors, 'the observer sees the panels'),
    surfaces = assert(surfaces, 'the observer sees the surfaces'),
    theme = assert(theme, 'the observer sees the theme'),
    owner = assert(owner, 'the observer is started'),
    panels = panels,
  }
end

-- Whether the menu action is selected, or nil when the menu lists no such action.
function savedState.selected(menus: menuContract.Service, id: string): boolean?
  for _, descriptor in menus:list() do
    if descriptor.id == id then
      return descriptor.selected
    end
  end
  return nil
end

return savedState
