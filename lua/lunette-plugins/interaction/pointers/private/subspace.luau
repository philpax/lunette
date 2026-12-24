-- Validates what a constraint declares free and intersects the declarations of a session's constraints into the
-- subspace that assists act within. Directions are in the workspace frame.
local plugin = require '@lunette-plugin'
local contracts = require '@lunette-contracts/interaction'

local subspace = {}

type Freedom = contracts.Freedom
type Subspace = contracts.Subspace

-- Below this length a direction, or what remains of it after removing the span of earlier ones, adds nothing.
local EPSILON = 1e-6

local AXES: { vector } = { vector.pack(1, 0, 0), vector.pack(0, 1, 0), vector.pack(0, 0, 1) }

local FIELDS = { 'translation', 'rotation', 'scale', 'contentSize', 'curvature' }
local COMPONENTS = { 'scale', 'contentSize', 'curvature' }

local function finite(value: number): boolean
  return value == value and math.abs(value) ~= math.huge
end

-- An orthonormal basis of the span of the directions, in their order.
local function orthonormal(directions: { vector }): { vector }
  local basis: { vector } = {}
  for _, direction in directions do
    local rest = direction
    for _, unit in basis do
      rest -= unit * vector.dot(rest, unit)
    end
    local length = vector.magnitude(rest)
    if length > EPSILON then
      basis[#basis + 1] = rest / length
    end
  end
  return basis
end

-- An orthonormal basis of the directions orthogonal to the span of the basis.
local function complement(basis: { vector }): { vector }
  local all = table.clone(basis)
  table.move(AXES, 1, #AXES, #all + 1, all)
  local whole = orthonormal(all)
  return table.move(whole, #basis + 1, #whole, 1, {})
end

local function directions(value: unknown, field: string, limit: number, where: string): { vector }
  if type(value) ~= 'table' then
    error(`interaction: {where} free {field} is a list of directions, not a {type(value)}`, 5)
  end
  local list: { vector } = {}
  for index, direction in ipairs(value :: { unknown }) do
    if type(direction) ~= 'vector' then
      error(`interaction: {where} free {field} {index} is a vector, not a {type(direction)}`, 5)
    end
    local x, y, z = vector.unpack(direction :: vector)
    if not (finite(x) and finite(y) and finite(z)) or vector.magnitude(direction :: vector) <= EPSILON then
      error(`interaction: {where} free {field} {index} is a finite direction of nonzero length`, 5)
    end
    list[index] = direction :: vector
  end
  if #list > limit then
    error(`interaction: {where} frees {field} along at most {limit} directions, not {#list}`, 5)
  end
  return list
end

-- Raises, naming the operation and the constraint's position, unless the value is a well-formed declaration.
function subspace.validate(value: unknown, where: string): Freedom?
  if value == nil then
    return nil
  end
  if type(value) ~= 'table' then
    error(`interaction: {where} free is a table, not a {type(value)}`, 4)
  end
  plugin.rejectUnknownFields('interaction: ' .. where .. ' free', value, FIELDS, 4)
  local fields = value :: { [string]: unknown }
  if fields.translation ~= nil then
    directions(fields.translation, 'translation', 3, where)
  end
  if fields.rotation ~= nil then
    directions(fields.rotation, 'rotation', 1, where)
  end
  for _, component in COMPONENTS do
    if fields[component] ~= nil and type(fields[component]) ~= 'boolean' then
      error(`interaction: {where} free {component} is a boolean, not a {type(fields[component])}`, 4)
    end
  end
  return value :: Freedom
end

-- The subspace that every declaration leaves free together. Translation spans intersect through their orthogonal
-- complements. Two rotation axes leave the orientation turning only where they are parallel.
function subspace.of(constraints: { read [number]: contracts.Constraint }): Subspace
  local normals: { vector } = {}
  local rotation: { vector } = table.clone(AXES)
  local components: { [string]: boolean } = { scale = true, contentSize = true, curvature = true }
  for _, constraint in constraints do
    local free = constraint.free
    if free then
      local translation = free.translation
      if translation then
        for _, normal in complement(orthonormal(table.clone(translation :: { vector }))) do
          normals[#normals + 1] = normal
        end
      end
      local turning = free.rotation
      if turning then
        local axis = turning[1]
        if axis == nil then
          rotation = {}
        elseif #rotation == 3 then
          rotation = { vector.normalize(axis) }
        elseif #rotation == 1 and vector.magnitude(vector.cross(rotation[1], vector.normalize(axis))) > EPSILON then
          rotation = {}
        end
      end
      for _, component in COMPONENTS do
        if (free :: { [string]: unknown })[component] == false then
          components[component] = false
        end
      end
    end
  end
  return table.freeze {
    translation = table.freeze(complement(orthonormal(normals))),
    rotation = table.freeze(rotation),
    scale = components.scale,
    contentSize = components.contentSize,
    curvature = components.curvature,
  }
end

return subspace
