-- The reference run's desktop: the shipped desktop with this plugin last, so it starts after every other plugin.
local desktop = require '@lunette-desktop'
local bindingsReference = require './plugin'

desktop.run {
  patches = { { insert = { id = 'dev/bindings-reference', definition = bindingsReference.definition } } },
}
