-- Switches workspaces with an animation. A consumer that finds no provider switches through lunette/workspaces.

local plugin = require '@lunette-plugin'
local workspaces = require '@lunette-contracts/workspaces'

local slide = {}

-- Both operations change the active workspace before they return, and only the drawing takes time. The provider changes
-- no panel's pose and saves nothing for the animation. It shows the final state at once when it cannot animate, such as
-- under reduced motion or without a cell, and when another switch begins.
export type Service = {
  -- Activates a workspace, and answers as lunette/workspaces does.
  read activate: (Service, workspaces.Id) -> (boolean, string?),
  -- Creates a workspace in a free cell of the grid and switches to it.
  read create: (Service, vector) -> (workspaces.Workspace?, string?),
  -- Whether an animation runs, during which the panels of the active workspace are hidden and take no input.
  read running: (Service) -> boolean,
}

export type Capability = plugin.Capability<Service>
slide.capability = plugin.capability<<Service>> { name = 'lunette/workspace-slide', version = 1 }

return slide
