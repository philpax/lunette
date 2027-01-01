-- Arranges unposed placements in separate workspaces unless the user has dropped them or they carry a persisted pose.
local plugin = require '@lunette-plugin'
local drops = require '@lunette-contracts/drops'
local frame = require '@lunette-contracts/frame'
local layouts = require '@lunette-contracts/layouts'
local panels = require '@lunette-contracts/panels'
local placement = require '@lunette-contracts/placement'
local tags = require '@lunette-contracts/tags'
local vocabulary = require '@lunette-contracts/vocabulary'
local workspaces = require '@lunette-contracts/workspaces'
local logging = require '@lunette-plugins/diagnostics/desktop-logging'

local config = require '@self/config'

export type Config = config.Config
export type Settings = config.Settings

local NAME = 'desktop/arrange'
local UPDATE_ORDER = -10

local required: plugin.Declaration = {
  drops.capability,
  frame.capability,
  layouts.capability,
  panels.capability,
  placement.capability,
  tags.capability,
}

-- A persisted window pose records a user-selected placement.
local function kept(panel: panels.WindowPanel): boolean
  local source = panel.source
  return not source.dead and type(source:getProperty(vocabulary.POSE_PROPERTY)) == 'string'
end

local function define(): plugin.Definition<Config>
  -- Dropped panels stay excluded while they remain live.
  local dropped: { [panels.Panel]: boolean } = setmetatable({} :: { [panels.Panel]: boolean }, { __mode = 'k' })
  return plugin.consumer<<Config, Settings>>({
    name = NAME,
    requires = required,
    schema = config.schema,
    init = function(context: plugin.Context, settings: Settings): ()
      local dropService: drops.Service = context:require(drops.capability)
      local frameService: frame.Service = context:require(frame.capability)
      local layoutService: layouts.Service = context:require(layouts.capability)
      local panelService: panels.Service = context:require(panels.capability)
      local placementService: placement.Service = context:require(placement.capability)
      local tagService: tags.Service = context:require(tags.capability)
      local workspaceService: workspaces.Service?
      local workspaceDisconnected = false

      local function chosen(): { tags.Tag }
        if #settings.tags == 0 then
          return tagService:all()
        end
        local result: { tags.Tag } = {}
        for _, name in settings.tags do
          local tag = tagService:find(name)
          if tag then
            result[#result + 1] = tag
          end
        end
        return result
      end

      local function candidates(): { panels.WindowPanel }
        local result: { panels.WindowPanel } = {}
        for _, placed in ipairs(placementService:placed()) do
          local panel = placed.panel
          if placed.properties.pose == nil and not dropped[panel] and not panel.dead and not kept(panel) then
            result[#result + 1] = panel
          end
        end
        return result
      end

      -- Selected tags come first, so a panel in several tags is arranged by the first selected one.
      local function ordered(): { tags.Tag }
        local selected: { tags.Tag } = {}
        local rest: { tags.Tag } = {}
        for _, tag in ipairs(chosen()) do
          local group = if tag.selected then selected else rest
          group[#group + 1] = tag
        end
        table.move(rest, 1, #rest, #selected + 1, selected)
        return selected
      end

      local function arrangeByWorkspace(service: workspaces.Service, waiting: { panels.WindowPanel }): ()
        local active = service:active().id
        local ids: { workspaces.Id } = {}
        for _, workspace in service:list() do
          if workspace.id ~= active then
            ids[#ids + 1] = workspace.id
          end
        end
        table.sort(ids)
        local included = if #settings.tags > 0 then chosen() else nil
        local groups: { [workspaces.Id]: { layouts.Panel } } = {}
        for _, panel in ipairs(waiting) do
          if included then
            local tagged = false
            for _, tag in ipairs(included) do
              if tag:has(panel) then
                tagged = true
                break
              end
            end
            if not tagged then
              continue
            end
          end
          local memberships = service:memberships(panel)
          local id: workspaces.Id?
          if service:isPinned(panel) or memberships[active] then
            id = active
          else
            for _, other in ipairs(ids) do
              if memberships[other] then
                id = other
                break
              end
            end
          end
          if id then
            local group = groups[id] or {}
            group[#group + 1] = panel
            groups[id] = group
          end
        end
        table.insert(ids, 1, active)
        for _, id in ipairs(ids) do
          local members = groups[id]
          if members then
            layoutService:apply { name = settings.layout, panels = members }
          end
        end
      end

      local function arrange(): ()
        local layout = settings.layout
        if layoutService:get(layout) == nil then
          return
        end
        local waiting = candidates()
        local service = workspaceService
        if service then
          arrangeByWorkspace(service, waiting)
          return
        end
        local done: { [panels.Panel]: boolean } = {}
        for _, tag in ipairs(ordered()) do
          local members: { layouts.Panel } = {}
          for _, panel in ipairs(waiting) do
            if not done[panel] and tag:has(panel) then
              members[#members + 1] = panel
              done[panel] = true
            end
          end
          layoutService:apply { name = layout, panels = members }
        end
        -- Without chosen tags every panel is arranged, including one in no tag.
        if #settings.tags == 0 then
          local rest: { layouts.Panel } = {}
          for _, panel in ipairs(waiting) do
            if not done[panel] then
              rest[#rest + 1] = panel
            end
          end
          if #rest > 0 then
            layoutService:apply { name = layout, panels = rest }
          end
        end
      end

      -- A drop of a surface that stands for a panel, such as a title bar, is a drop of that panel.
      dropService:onDropped(context, {
        run = function(drop: drops.Drop)
          local surface = drop.surface
          if surface.kind == 'window' or surface.kind == 'monitor' then
            local panel = panelService:forSource(surface.source)
            if panel then
              dropped[panel] = true
            end
          end
        end,
      })
      panelService:onRemoved(context, { run = arrange })
      placementService:onPlaced(context, { run = arrange })
      layoutService:onChanged(context, { run = arrange })
      tagService:onChanged(context, { run = arrange })
      context:child(plugin.consumer<<{}, {}>>({
        name = NAME .. '/workspaces',
        requires = { workspaces.capability },
        init = function(child: plugin.Context, _settings: {}): ()
          local service = child:require(workspaces.capability)
          child:effect(function(): () -> ()
            workspaceService = service
            workspaceDisconnected = false
            return function(): ()
              workspaceService = nil
              workspaceDisconnected = true
            end
          end)
          service:onChanged(child, { run = arrange })
          arrange()
        end,
      }).definition)
      local reported: { [string]: boolean } = {}
      frameService:onUpdate(context, {
        phase = 'scene',
        order = UPDATE_ORDER,
        run = function(): ()
          local name = settings.layout
          local entry = layoutService:get(name)
          if entry == nil and not reported[name] then
            reported[name] = true
            local names: { string } = {}
            for _, registered in layoutService:list() do
              names[#names + 1] = registered.name
            end
            local known = if #names == 0
              then 'no layout is registered'
              else 'the registered layouts are ' .. table.concat(names, ', ')
            logging.report('desktop/arrange: ' .. name .. ' is not a registered layout; ' .. known, 'warn')
          elseif entry and (entry.continuous or workspaceDisconnected) then
            workspaceDisconnected = false
            arrange()
          end
        end,
      })
      arrange()
    end,
  }).definition
end

return table.freeze { definition = define }
