-- What a change to a panel makes stale. The host keeps a panel's placement and its packed drawing from one frame to the
-- next, so whatever changes something that they read says so here.

local records = require './records'

local stale = {}

-- Has the host place the panel's nodes again, and pack its drawing from the new places.
function stale.placement(panel: records.Panel): ()
  panel.unplaced, panel.unpacked = true, true
end

-- Has the host pack the panel's drawing again from the recordings that its nodes have.
function stale.packing(panel: records.Panel): ()
  panel.unpacked = true
end

-- Has the host run the node's visuals again.
function stale.recording(node: records.Node): ()
  node.primitives = nil
  node.panel.unpacked = true
end

return stale
