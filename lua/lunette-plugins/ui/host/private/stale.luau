-- What a change to a panel makes stale. The host keeps a panel's placement and its packed drawing from one frame to the
-- next, so whatever changes something that they read says so here. A change to one node has only that node and what is
-- in it placed and packed again.

local records = require './records'

local stale = {}

-- Has the host place all the panel's nodes again, and pack its whole drawing from the new places.
function stale.placement(panel: records.Panel): ()
  panel.unplaced, panel.unpacked = true, true
end

-- Has the host pack the panel's whole drawing again from the recordings that its nodes have.
function stale.packing(panel: records.Panel): ()
  panel.unpacked = true
end

-- Has the host place the node and what is in it at the height of its new lift.
function stale.lift(node: records.Node): ()
  node.panel.raised[node] = true
end

-- Has the host run the node's visuals again.
function stale.recording(node: records.Node): ()
  node.primitives = nil
  node.panel.redrawn[node] = true
end

return stale
