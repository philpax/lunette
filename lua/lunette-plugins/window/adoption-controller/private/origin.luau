-- Opens a later window of an application just in front of the window that it came from, rather than where the arrangement
-- would put it. The compositor does not say which window opened another, so the origin is the one of the application's
-- windows that holds keyboard focus, or the newest.
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local focusContract = require '@lunette-contracts/focus'
local panels = require '@lunette-contracts/panels'
local rules = require '@lunette-contracts/rules'
local vocabulary = require '@lunette-contracts/vocabulary'
local curved = require '@lunette-plugins/graphics/curved-surface'

local origin = {}

local NAME = 'desktop/adoption/origin'
-- Over a saved arrangement, whose slots know only the order that an application's windows opened in, and under the pose
-- that the user gave this window.
local PRECEDENCE = (vocabulary.PRECEDENCE.persisted + vocabulary.PRECEDENCE.native) / 2

-- Whether two windows belong to one running application, which has one process and one application id. Every X11 window
-- has the X11 bridge's process, so the process alone does not tell, and two instances of an application share the id.
local function related(first: lunette.Window, second: lunette.Window): boolean
  local appId = first.appId
  if appId == nil or appId == '' or appId ~= second.appId then
    return false
  end
  local one, other = first.process, second.process
  return one ~= nil and other ~= nil and one.id == other.id
end

-- How far the panel's edges come forward of its centre, which a panel that bends towards the user does.
local function rise(panel: panels.Panel): number
  local surface = curved.surface(panel.width, panel.height, panel.curve, panel.curveAxis)
  local forward = 0
  for _, u in { 0, panel.width } do
    for _, v in { 0, panel.height } do
      local _, _, z = curved.point(surface, u, v)
      forward = math.max(forward, z)
    end
  end
  return forward
end

-- The pose in front of the origin by the gap, or in front of the panels that already stand there, so that two windows
-- that open from one do not coincide.
local function before(panel: panels.Panel, all: { read [number]: panels.Panel }, gap: number): Mat4
  local pose = lovr.math.newMat4(panel.pose):translate(0, 0, rise(panel) + gap)
  local function taken(): boolean
    local here = vector.create(pose:getPosition())
    for _, other in all do
      if
        not other.dead
        and not other.hidden
        and vector.magnitude(vector.create(other.pose:getPosition()) - here) < gap / 2
      then
        return true
      end
    end
    return false
  end
  for _ = 1, #all do
    if not taken() then
      break
    end
    pose:translate(0, 0, gap)
  end
  return pose
end

function origin.attach(context: plugin.Context, gap: number): ()
  context:child(plugin.consumer<<{}, {}>>({
    name = NAME,
    requires = { rules.capability, panels.capability },
    init = function(child: plugin.Context, _settings: {}): ()
      local ruleService: rules.Service = child:require(rules.capability)
      local panelService: panels.Service = child:require(panels.capability)
      local focus = plugin.connectOptional(child, NAME .. '/focus', focusContract.capability)

      local function originOf(window: lunette.Window): panels.Panel?
        local connection = focus()
        local focused = if connection then connection.service:focusedSink() else nil
        local newest: panels.Panel?, id = nil, 0
        for _, candidate in lunette.windows() do
          -- An older window is resolved first when a reload places every window again, so it cannot follow a newer one.
          if candidate.dead or candidate.id >= window.id or not related(window, candidate) then
            continue
          end
          local panel = panelService:forSource(candidate)
          if panel == nil or panel.dead or panel.hidden then
            continue
          end
          if focused ~= nil and candidate.sink == focused then
            return panel
          elseif candidate.id > id then
            newest, id = panel, candidate.id
          end
        end
        return newest
      end

      ruleService:addSource(child, {
        name = NAME,
        precedence = PRECEDENCE,
        resolve = function(window: lunette.Window): rules.Properties?
          local panel = originOf(window)
          return if panel then { pose = before(panel, panelService:all(), gap) } else nil
        end,
      })
    end,
  }).definition)
end

return origin
