local schema = require '@lunette-plugin/schema'
local contracts = require '@lunette-contracts/interaction'

export type DriveBase = (contracts.Pointer, contracts.Input, { read [number]: contracts.Surface }) -> ()
export type Drive = (contracts.Pointer, contracts.Input, { read [number]: contracts.Surface }, DriveBase) -> ()

local function drive(
  pointer: contracts.Pointer,
  input: contracts.Input,
  surfaces: { read [number]: contracts.Surface },
  base: DriveBase
): ()
  base(pointer, input, surfaces)
end

local TUNING = schema.object {
  reach = schema.default(schema.number())(8),
  grabDeadZone = schema.default(schema.number())(0.006),
  scrollScale = schema.default(schema.number())(900),
  toolkitScrollScale = schema.default(schema.number())(900),
  scrollDeadZone = schema.default(schema.number())(0.2),
  reachScale = schema.default(schema.number())(1.2),
  reachMinimum = schema.default(schema.number())(0.2),
  reachMaximum = schema.default(schema.number())(6),
  resizeMinimum = schema.default(schema.number())(0.15),
}
local function defaultCallback<F>(callback: F): schema.Schema<F?, F>
  return schema.default(schema.callback(callback))(callback)
end

type ConfigurationShape<D> = {
  tuning: schema.Schema<schema.Input<typeof(TUNING)>?, schema.Output<typeof(TUNING)>>,
  focusOnPress: schema.Schema<boolean?, boolean>,
  trackingGrace: schema.Schema<number?, number>,
  coalescingInterval: schema.Schema<number?, number>,
  resizeDeadline: schema.Schema<number?, number>,
  drive: schema.Schema<D?, D>,
}
local function configuration<D>(driveHook: D): schema.Schema<
  schema.ObjectInput<ConfigurationShape<D>>,
  schema.ObjectOutput<ConfigurationShape<D>>
>
  return schema.object {
    tuning = schema.default(TUNING)(TUNING.parse {}),
    focusOnPress = schema.default(schema.boolean())(true),
    -- How long, in seconds, an interactor that lost tracking stays attached to its session before the session goes on
    -- without it, or commits when it was the last.
    trackingGrace = schema.default(schema.number { minimum = 0 })(0.3),
    -- How long, in seconds, a coalescing session waits for another step before it commits.
    coalescingInterval = schema.default(schema.number { minimum = 0 })(0.5),
    -- How long, in seconds, a committed resize waits for the client to answer the request before its drop and its
    -- history entry take the size the client has committed by then, and the panel stops waiting for the answer.
    resizeDeadline = schema.default(schema.number { minimum = 0 })(1),
    drive = defaultCallback(driveHook),
  }
end
local SCHEMA = configuration<<Drive>>(drive)

export type Config = schema.Input<typeof(SCHEMA)>
export type Settings = schema.Output<typeof(SCHEMA)>

return { schema = SCHEMA }
