-- Renders the cube switcher from the head: its tiles over a darkened scene, the cursor's tile readable in a full volume,
-- and nothing left once it closes. Then renders the slide, whose end is what an instant switch shows. The snapshots are
-- large enough to judge the labels.

local testing = require '@testing'
local cube = require '@lunette-plugins/workspace/cube'
local decorations = require '@lunette-plugins/panels/decorations'
local menu = require '@lunette-contracts/menu'
local menus = require '@lunette-plugins/menu/action-registry'
local slide = require '@lunette-plugins/workspace/slide'
local slideContract = require '@lunette-contracts/workspace-slide'
local ui = require './support/ui'
local workspaceScene = require './support/workspace-scene'

local expect = testing.expect
local test = testing.suite()

local WIDTH, HEIGHT = 1600, 1200
local FOV = 62
local LOOK = vector.pack(0, 1.46, -0.78)
-- The switcher's defaults: the middle of its volume, the side of a tile, and the distance between two.
local MIDDLE = workspaceScene.HEAD + vector.pack(0, -0.1, -0.75)
local TILE, PITCH = 0.15, 0.185

local PANELS: { { workspaceScene.Window } } = {
  {
    { kind = 'code', x = -0.5, width = 0.9, height = 0.6 },
    { kind = 'terminal', x = 0.55, width = 0.8, height = 0.5 },
  },
  { { kind = 'mail', x = 0, width = 1.1, height = 0.7 } },
  {
    { kind = 'browser', x = -0.7, width = 1, height = 0.65 },
    { kind = 'document', x = 0.15, width = 0.5, height = 0.7 },
    { kind = 'photo', x = 0.85, y = 0.15, width = 0.6, height = 0.4 },
  },
  { { kind = 'photo', x = 0, width = 1.6, height = 0.9, z = 1.6 } },
  {
    { kind = 'terminal', x = -0.8, width = 0.6, height = 0.4 },
    { kind = 'terminal', x = -0.8, y = 0.5, width = 0.6, height = 0.4 },
    { kind = 'code', x = 0.1, y = 0.2, width = 1, height = 0.8 },
    { kind = 'browser', x = 1.1, width = 0.8, height = 0.6 },
  },
}
local NAMES = { 'Writing', 'Mail', 'Research', 'Photos', 'Build', 'Music', 'Chat', 'Notes', 'Planning meeting notes' }

local function boot(config: cube.Config?): workspaceScene.Desk
  return workspaceScene.boot {
    { definition = decorations.definition, config = {} },
    { definition = menus.definition, config = {} },
    { definition = cube.definition, config = config or {} },
  }
end

local function toggle(desk: workspaceScene.Desk): ()
  local session = assert(desk.scene.fixture.session)
  local actions = assert(session:observe(menu.capability).service)
  assert(actions:invoke('desktop/workspace-cube').kind == 'invoked')
  desk.scene.fixture:step()
end

local function render(desk: workspaceScene.Desk): Image
  return workspaceScene.render(desk, WIDTH, HEIGHT, LOOK, FOV)
end

-- How bright the image is at a point, as the sum of its channels, and how far blue stands above red there.
local function look(image: Image, point: vector): (number, number)
  local red, green, blue = image:getPixel(workspaceScene.pixel(image, LOOK, FOV, point))
  return red + green + blue, blue - red
end

-- The left end of the cursor's label, which holds no text.
local LABEL = MIDDLE + vector.pack(-TILE * 0.46, -TILE * 0.42, TILE / 2)

-- Opens the switcher on the middle of 27 workspaces.
local function full(config: cube.Config?): workspaceScene.Desk
  local desk = boot(config)
  local home: string? = nil
  local index = 0
  for z = -1, 1 do
    for y = 1, -1, -1 do
      for x = -1, 1 do
        index += 1
        local name = if index % 7 == 0 then nil else NAMES[index % #NAMES + 1] .. (if index > 9 then ` {index}` else '')
        local id = desk:workspace(vector.pack(x, y, z), name, PANELS[index % #PANELS + 1])
        if x == 0 and y == 0 and z == 0 then
          home = id
        end
      end
    end
  end
  desk.ws:activate(assert(home))
  toggle(desk)
  return desk
end

test('the switcher marks the cursor over a darkened scene and leaves nothing behind', function()
  local desk = boot()
  desk:workspace(vector.pack(0, 0, 0), 'Writing', PANELS[1])
  local before = render(desk)
  toggle(desk)
  local open = render(desk)
  ui.snapshot('workspace-cube-one', open)
  local light, tint = look(open, LABEL)
  expect.truthy(light > (look(before, LABEL)) + 0.5 and tint > 0.05, "the cursor's label draws in the accent colour")
  -- The front of the frame of the free tile below and in front of the cursor's.
  local frame = MIDDLE + vector.pack(TILE * 0.2, -PITCH - TILE * 0.49, PITCH + TILE * 0.448)
  expect.truthy((look(open, frame)) > (look(before, frame)) + 0.4, 'a free tile shows where a workspace can go')
  toggle(desk)
  expect.equal(workspaceScene.difference(before, render(desk)), 0, 'the scene returns once the switcher closes')
  desk:close()
end)

test('five workspaces among free tiles', function()
  local desk = boot()
  local home = desk:workspace(vector.pack(0, 0, 0), 'Writing', PANELS[1])
  desk:workspace(vector.pack(1, 0, 0), 'Mail', PANELS[2])
  desk:workspace(vector.pack(-1, 0, 0), 'Research', PANELS[3])
  desk:workspace(vector.pack(0, 1, 0), nil, PANELS[4])
  desk:workspace(vector.pack(0, -1, 0), 'Build', PANELS[5])
  local music = desk:toolkit('Music', lovr.math.newMat4():translate(0.05, 1.05, -0.8):rotate(-0.5, 1, 0, 0))
  assert(desk.ws:pin(assert(music:surface())))
  desk.ws:activate(home)
  toggle(desk)
  ui.snapshot('workspace-cube-five', render(desk))
  desk:close()
end)

test('the cursor stays readable in the centre of a full volume, and a budget bounds the miniatures', function()
  local desk = full()
  local thinned = render(desk)
  local draws = desk.draws
  ui.snapshot('workspace-cube-dense', thinned)
  local light, tint = look(thinned, LABEL)
  expect.truthy(light > 1.5 and tint > 0.05, "the cursor's label shows through the tiles in front")
  desk:close()
  desk = full { panels = 0 }
  render(desk)
  local bare = desk.draws
  desk:close()
  desk = full { panels = 10 }
  render(desk)
  -- A window takes one draw for its content and one for its border. LÖVR merges some neighbouring draws.
  local added = desk.draws - bare
  expect.truthy(added > 0 and added <= 20, `a budget of ten windows adds at most twenty draws, not {added}`)
  desk:close()
  -- The scene's own panels are among the draws.
  expect.truthy(bare < 250, `27 workspaces without miniatures take {bare} draws`)
  expect.truthy(draws - bare <= 192, `the default budget holds: {draws - bare}`)
  desk = full { thinning = 0 }
  local within = MIDDLE + vector.pack(0, TILE * 0.05, -TILE * 0.4)
  expect.truthy(
    (look(render(desk), within)) > (look(thinned, within)) + 0.4,
    "without thinning, the tile in front covers the cursor's miniature"
  )
  desk:close()
end)

test('the cursor on a free tile', function()
  local desk = boot()
  desk:workspace(vector.pack(0, 0, 0), 'Writing', PANELS[1])
  desk:workspace(vector.pack(1, 0, 0), 'Mail', PANELS[2])
  toggle(desk)
  lovr.keypressed('up', 0, false)
  lovr.keyreleased('up', 0)
  for _ = 1, 60 do
    desk.scene.fixture:step()
  end
  ui.snapshot('workspace-cube-free', render(desk))
  desk:close()
end)

test('a slide draws both workspaces and ends as an instant switch does', function()
  local desk = workspaceScene.boot {
    { definition = decorations.definition, config = {} },
    { definition = slide.definition, config = {} },
  }
  local ahead = vector.pack(0, 1.45, -1)
  local function view(): Image
    desk.scene.fixture:step()
    return workspaceScene.render(desk, WIDTH, HEIGHT, ahead, 80)
  end
  local writing = desk:workspace(vector.pack(0, 0, 0), 'Writing', PANELS[1])
  desk:toolkit('Music', lovr.math.newMat4():translate(0.05, 1.05, -0.8):rotate(-0.5, 1, 0, 0))
  local research = desk:workspace(vector.pack(1, 0, 0), 'Research', PANELS[3])
  local instant = view()
  desk.ws:activate(writing)
  local before = view()
  local service = assert(assert(desk.scene.fixture.session):observe(slideContract.capability).service)
  assert(service:activate(research))
  desk.scene.fixture:step(0.12)
  local middle = view()
  ui.snapshot('workspace-slide-middle', middle)
  expect.truthy(service:running(), 'the slide is under way')
  expect.truthy(workspaceScene.difference(middle, before) > 0.2, 'the outgoing panels have moved')
  expect.truthy(workspaceScene.difference(middle, instant) > 0.2, 'and the incoming ones are not in place')
  desk.scene.fixture:step(0.2)
  expect.falsy(service:running())
  expect.equal(workspaceScene.difference(view(), instant), 0, 'the end is what an instant switch shows')
  desk:close()
end)

return test
