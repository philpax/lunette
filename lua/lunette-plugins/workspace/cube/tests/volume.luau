-- Covers the geometry of the volume: which tiles show as the cursor scrolls, what thins, what a ray meets, how a drag
-- snaps, and how miniatures keep their panels' arrangement.
local testing = require '@testing'
local depth = require '../private/depth'
local drag = require '../private/drag'
local miniature = require '../private/miniature'
local volume = require '../private/volume'
local expect = testing.expect
local test = testing.suite()

local SHAPE: volume.Shape = { tile = 0.15, pitch = 0.185, thinning = 0.9 }
local EYE = vector.pack(0, 0.1, 0.75)
local ORIGIN = vector.pack(0, 0, 0)

local function tilesAt(focus: vector, cursor: vector, occupied: { [vector]: boolean }?): { [vector]: volume.Tile }
  local list: { volume.Tile } = {}
  volume.tiles(SHAPE, focus, cursor, EYE, occupied or {}, list)
  local found: { [vector]: volume.Tile } = {}
  for index, tile in list do
    found[tile.cell] = tile
    local after = list[index + 1]
    expect.truthy(after == nil or after.distance <= tile.distance, 'the farthest tiles come first')
  end
  return found
end

test('the volume around the cursor is present, and tiles fade beyond it in every direction', function(): ()
  local shown = tilesAt(ORIGIN, ORIGIN)
  for x = -1, 1 do
    for y = -1, 1 do
      for z = -1, 1 do
        local tile = assert(shown[vector.pack(x, y, z)] or (x == 0 and z == 1 and {} :: any), `{x} {y} {z} shows`)
        expect.truthy(tile.presence == nil or tile.presence == 1, 'an inner tile is fully present')
      end
    end
  end
  local beside, corner = assert(shown[vector.pack(2, 0, 0)]), shown[vector.pack(2, 2, 2)]
  expect.truthy(beside.opacity > 0 and beside.opacity < 0.5, 'a tile beyond the volume is faint')
  expect.equal(corner, nil, 'and one farther out is gone')
  expect.equal(shown[vector.pack(3, 0, 0)], nil)
end)

test('scrolling brings tiles in at one side and takes them out at the other', function(): ()
  local cursor = vector.pack(1, 0, 0)
  local ahead = vector.pack(2, 0, 0)
  local before = assert(tilesAt(ORIGIN, cursor)[ahead]).presence
  local during = assert(tilesAt(vector.pack(0.5, 0, 0), cursor)[ahead]).presence
  local after = assert(tilesAt(cursor, cursor)[ahead]).presence
  expect.truthy(before < during and during < after, 'a tile ahead of the cursor comes into view')
  expect.equal(after, 1)
  local far = vector.pack(1000, -1000, 1000)
  expect.equal(assert(tilesAt(far, far)[far]).opacity, 1, 'the grid goes on in every direction')
end)

test('the list of tiles stays bounded and is reused', function(): ()
  local list: { volume.Tile } = {}
  local most = 0
  for part = 0, 10 do
    local focus = vector.pack(part / 10, part / 10, part / 10)
    volume.tiles(SHAPE, focus, ORIGIN, vector.pack(0, 0, 5), {}, list)
    most = math.max(most, #list)
  end
  expect.truthy(most <= 125, `at most five tiles on a side show, not {most}`)
end)

test('tiles between the eye and the cursor thin, as strongly as the option says', function(): ()
  local front = vector.pack(0, 0, 1)
  local covering = volume.covering(SHAPE, volume.centre(SHAPE, front, ORIGIN), ORIGIN, EYE)
  expect.equal(covering, 1, 'the tile in front covers the cursor')
  local behind = volume.covering(SHAPE, volume.centre(SHAPE, vector.pack(0, 0, -1), ORIGIN), ORIGIN, EYE)
  expect.equal(behind, 0, 'the one behind does not')
  local beside = volume.covering(SHAPE, volume.centre(SHAPE, vector.pack(1, 0, 0), ORIGIN), ORIGIN, EYE)
  expect.equal(beside, 0, 'nor does one beside it')
  local function opacity(thinning: number): number
    local list: { volume.Tile } = {}
    volume.tiles({ tile = 0.15, pitch = 0.185, thinning = thinning }, ORIGIN, ORIGIN, EYE, {}, list)
    for _, tile in list do
      if tile.cell == front then
        return tile.opacity
      end
    end
    return 0
  end
  expect.equal(opacity(0), 1, 'no thinning leaves it opaque')
  expect.near(opacity(0.5), 0.5, 1e-6)
  expect.equal(opacity(1), 0, 'full thinning removes it')
end)

test('a ray meets what is drawn: a workspace anywhere, and a free tile first at its sign', function(): ()
  local far = vector.pack(1, 0, -1)
  local list: { volume.Tile } = {}
  volume.tiles(SHAPE, ORIGIN, ORIGIN, EYE, { [far] = true }, list)
  local function at(point: vector): vector?
    local tile = volume.hit(SHAPE, list, ORIGIN, EYE, vector.normalize(point - EYE))
    return if tile then tile.cell else nil
  end
  local centre = volume.centre(SHAPE, far, ORIGIN)
  expect.equal(at(centre + vector.pack(0, 0.04, 0)), far, 'a workspace behind free tiles takes the ray')
  expect.equal(at(ORIGIN), ORIGIN, "the cursor's tile takes a ray through the thinned one in front")
  local near = vector.pack(1, 0, 0)
  local sign = volume.centre(SHAPE, near, ORIGIN) + volume.SIGN * SHAPE.tile
  expect.equal(at(sign), near, 'the sign of a free tile takes it')
  expect.equal(at(vector.pack(3, 0, 0)), nil, 'a ray past every tile meets none')
end)

test('a drag steps by whole tiles, holds at an edge, and takes other steps along', function(): ()
  local held = drag.new(vector.pack(2, 0, 0), ORIGIN)
  local function across(tiles: number): vector
    drag.follow(held, vector.pack(tiles * SHAPE.pitch, 0, 0), nil, SHAPE.pitch, 0.07)
    return drag.cell(held)
  end
  expect.equal(across(0.6), vector.pack(2, 0, 0), 'a motion just past the middle holds')
  expect.equal(across(0.7), vector.pack(3, 0, 0), 'one farther steps')
  expect.equal(across(0.4), vector.pack(3, 0, 0), 'and holds on the way back')
  expect.equal(across(0.3), vector.pack(2, 0, 0))
  held.base += vector.pack(0, 0, 1)
  expect.equal(across(-1), vector.pack(1, 0, 1), 'a step in depth stays')
  expect.equal(across(1e6), vector.pack(14, 0, 1), 'a ray that grazes the plane does not throw the cursor away')
  expect.equal(drag.onPlane(held, EYE, vector.pack(1, 0, 0)), nil, 'a ray along the plane gives no point')
  expect.equal(drag.onPlane(held, EYE, vector.pack(0, 0, 1)), nil, 'nor does one away from it')
end)

test('a wheel steps by notches and a pushed thumbstick repeats after a wait', function(): ()
  local state = depth.new()
  expect.equal(depth.wheel(state, 0.5), 0, 'half a notch waits')
  expect.equal(depth.wheel(state, 0.5), -1, 'for its other half')
  expect.equal(depth.wheel(state, 0.5), 0)
  expect.equal(depth.wheel(state, -1), 1, 'a turn back forgets the part of a notch')
  expect.equal(depth.stick(state, 0.3, 0.1), 0, 'a light touch is no push')
  expect.equal(depth.stick(state, 1, 0.1), -1, 'a push steps at once')
  local steps = 0
  for _ = 1, 10 do
    depth.settle(state)
    steps += depth.stick(state, 1, 0.1)
  end
  expect.equal(steps, -3, 'and repeats while it lasts')
  depth.settle(state)
  depth.settle(state)
  expect.equal(depth.stick(state, 1, 0.1), -1, 'a new push steps at once again')
end)

test('a miniature keeps the arrangement, fits its room, and faces the user', function(): ()
  local function panel(x: number, z: number, yaw: number, width: number): any
    return {
      dead = false,
      width = width,
      height = 0.5,
      pose = lovr.math.newMat4():translate(x, 1.5, z):rotate(yaw, 0, 1, 0),
    }
  end
  local room = vector.pack(0.14, 0.1, 0.13)
  -- Two panels to the user's right, which face -X.
  local first, second = panel(1.2, -0.4, -math.pi / 2, 0.6), panel(1.2, 0.5, -math.pi / 2, 0.9)
  local items, omitted = miniature.build({ first, second }, {}, room, 12)
  expect.equal(#items, 2)
  expect.equal(omitted, 0)
  local byPanel = {}
  for _, item in items do
    byPanel[item.surface] = item
    local x, y, z = item.pose:mul(0, 0, 1, 0)
    expect.near(z, 1, 1e-4, 'the arrangement turns to face the user')
    expect.near(x + y, 0, 1e-4)
  end
  local a, b = byPanel[first], byPanel[second]
  expect.equal(a.scale, b.scale, 'both panels share one scale')
  local apart = vector.pack(b.pose:getPosition()) - vector.pack(a.pose:getPosition())
  expect.near(vector.magnitude(apart), 0.9 * a.scale, 1e-4, 'their distance is to that scale')
  expect.near(math.abs(apart.x) * 1 + (0.3 + 0.45) * a.scale, 0.14, 1e-4, 'the arrangement fills the width')
  local many = {}
  for index = 1, 20 do
    table.insert(many, panel(index, -2, 0, index / 10))
  end
  local kept, left = miniature.build(many, {}, room, 12)
  expect.equal(#kept, 12, 'a miniature holds only so many')
  expect.equal(left, 8, 'and counts the rest')
  expect.equal(#miniature.build({}, {}, room, 12), 0, 'an empty workspace has no miniature')
  local wide = panel(0, -2, 0, 3)
  items, omitted = miniature.build({ first, second }, { wide }, room, 2)
  expect.equal(omitted, 1)
  for _, item in items do
    expect.falsy(item.pinned, "a workspace's own panels keep their room when a larger pinned panel does not fit")
  end
  items = miniature.build({}, { wide }, room, 12)
  expect.truthy(#items == 1 and items[1].pinned, 'a pinned panel shows on its own')
end)

return test
