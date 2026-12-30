-- Registers every binding that a plugin acts on, whatever the input method, and executes the key chords it binds. The
-- broker takes physical key presses before delivery, and a matched press, repeats included, goes no further. A matched
-- chord's repeats run its binding again only where the binding opts in.
-- docs/manipulation.md#bindings states the registration, context, shadowing, reservation, conflict, and inspection
-- guarantees, and docs/input.md#key-routing-order states where the broker runs.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local inspection = require '@lunette-contracts/inspection'

local bindings = {}

export type Owner = plugin.Owner

-- The contexts in which a binding applies. `bindings.CONTEXTS` lists them from most to least specific, with the
-- description that inspection reports for each. Every context other than always is active for the input methods that
-- its holders name, so a context that a controller grab makes active leaves the mouse and keyboard bindings alone.
export type Context =
  'keyboard-manipulation'
  | 'key-routing'
  | 'session'
  | 'grab'
  | 'payload'
  | 'selecting-panels'
  | 'selection'
  | 'focused-control'
  | 'always'

export type ContextDescription = {
  read name: Context,
  read title: string,
  read description: string,
}

bindings.CONTEXTS = table.freeze {
  table.freeze {
    name = 'keyboard-manipulation',
    title = 'During a keyboard manipulation',
    description = 'While a manipulation that a key chord started, such as a keyboard move, is in progress. Applies to '
      .. 'mouse and keyboard bindings.',
  },
  table.freeze {
    name = 'key-routing',
    title = 'During a manipulation that holds key routing',
    description = 'While a manipulation that holds key routing is in progress, such as a keyboard manipulation or any '
      .. 'manipulation that the mouse drives. The manipulation receives every key before any other binding. Applies '
      .. 'to mouse and keyboard bindings.',
  },
  table.freeze {
    name = 'session',
    title = 'During a manipulation',
    description = 'While a manipulation of a panel is in progress. Applies to the bindings of the input method that '
      .. 'drives the manipulation.',
  },
  table.freeze {
    name = 'grab',
    title = 'While grabbing',
    description = 'While a grab holds a panel. Applies to the bindings of the input method that grabs.',
  },
  table.freeze {
    name = 'payload',
    title = 'While carrying a drag payload',
    description = 'While the mouse cursor carries a drag payload, such as an application pulled from the launcher.',
  },
  table.freeze {
    name = 'selecting-panels',
    title = 'While selecting panels',
    description = 'While Select panels mode is on.',
  },
  table.freeze {
    name = 'selection',
    title = 'With a selection',
    description = 'While a panel is selected.',
  },
  table.freeze {
    name = 'focused-control',
    title = 'While a toolkit panel has focus',
    description = 'While a toolkit panel holds session focus. A controller input in this context applies only while '
      .. "that hand's ray points at no surface and no ray drives a manipulation.",
  },
  table.freeze {
    name = 'always',
    title = 'Always',
    description = 'Whenever the input method reaches lunette.',
  },
} :: { ContextDescription }

-- Where a binding in the always context exists: only while no XR session runs, or only while lunette runs the
-- compiled-in safe mode. A plugin registers only simulator bindings, because safe mode runs no plugins.
export type Availability = 'simulator' | 'safe-mode'

bindings.AVAILABILITIES = table.freeze {
  table.freeze {
    name = 'simulator',
    title = 'In the desktop simulator',
    description = 'Bindings in the always context that exist only while no XR session runs.',
  },
  table.freeze {
    name = 'safe-mode',
    title = 'In safe mode',
    description = 'Bindings in the always context that exist only while lunette runs the compiled-in safe mode.',
  },
} :: { { read name: Availability, read title: string, read description: string } }

-- The input methods for which a registration names inputs: mouse and keyboard, motion controllers, and hands.
export type Method = 'keyboardMouse' | 'controllers' | 'hands'

bindings.METHODS = table.freeze { 'keyboardMouse', 'controllers', 'hands' } :: { Method }

-- A hold applies while the control is held, and for as long as `hold` states when it has a duration.
export type Gesture = 'tap' | 'hold' | 'drag' | 'double-tap'
export type SurfaceClass = 'content' | 'titlebar' | 'frame-edge' | 'handle' | 'empty'
-- `lunette` stands for the lunette modifier, which the bindings entry's settings choose. Lock modifiers and AltGr never
-- take part in a chord.
export type Modifier = 'control' | 'alt' | 'logo' | 'shift' | 'lunette'
export type MouseControl = 'primary' | 'secondary' | 'middle' | 'wheel'
-- Face buttons are named by role, which the laser's configuration maps to the buttons of a controller profile.
export type ControllerControl =
  'trigger'
  | 'grip'
  | 'thumbstick-press'
  | 'thumbstick-up'
  | 'thumbstick-down'
  | 'thumbstick-left'
  | 'thumbstick-right'
  | 'lower-face'
  | 'upper-face'
  | 'thumbrest'
  | 'thumbtap'
  | 'touchpad'
  | 'menu'
  | 'dpad-up'
  | 'dpad-down'
  | 'dpad-left'
  | 'dpad-right'
  | 'shoulder'
  | 'nib'
export type HandControl = 'pinch' | 'grasp'
export type Hand = 'left' | 'right'

-- A key lands on the keyboard focus rather than on a surface, so a key input has no surface class and overlaps every
-- class. A binding that acts on the panel under the cursor says so in its description.
export type KeyInput = {
  read kind: 'key',
  read controls: { read [number]: KeyCode },
  -- The exact modifiers held with the key. None by default.
  read modifiers: { read [number]: Modifier }?,
  -- A tap by default.
  read gestures: { read [number]: Gesture }?,
  read hold: number?,
}

export type MouseInput = {
  read kind: 'mouse',
  read controls: { read [number]: MouseControl },
  read modifiers: { read [number]: Modifier }?,
  read gestures: { read [number]: Gesture }?,
  -- Every class by default.
  read surfaces: { read [number]: SurfaceClass }?,
}

export type ControllerInput = {
  read kind: 'controller',
  read controls: { read [number]: ControllerControl },
  -- Either hand by default. Both hands named with one control and a hold mean that control held on each hand.
  read hands: { read [number]: Hand }?,
  read gestures: { read [number]: Gesture }?,
  read hold: number?,
  read surfaces: { read [number]: SurfaceClass }?,
}

export type HandInput = {
  read kind: 'hand',
  read controls: { read [number]: HandControl },
  read hands: { read [number]: Hand }?,
  read gestures: { read [number]: Gesture }?,
  read hold: number?,
  read surfaces: { read [number]: SurfaceClass }?,
}

export type Input = KeyInput | MouseInput | ControllerInput | HandInput

-- The inputs of one input method: key and mouse inputs for mouse and keyboard, controller inputs for controllers, and
-- hand inputs for hands. `label` names them for a reader where the name built from the inputs reads poorly.
export type Inputs = {
  read label: string?,
  read inputs: { read [number]: Input },
}

export type Press = {
  read key: KeyCode,
  read modifiers: { read [number]: lunette.ModifierName },
  read isRepeat: boolean,
}

-- What a binding acts on: a panel, or the session as a whole. A reader of the listing groups bindings by it.
export type Subject = 'panel' | 'session'

export type Spec = {
  -- Lowercase words joined by hyphens. The binding's id is the registering entry's id, a full stop, and the name.
  read name: string,
  -- A few words that name the action beside its input, such as `Move`, where the description is too long.
  read title: string,
  read description: string,
  read context: Context,
  -- The session by default.
  read subject: Subject?,
  read availability: 'simulator'?,
  read keyboardMouse: Inputs?,
  read controllers: Inputs?,
  read hands: Inputs?,
  -- The broker runs this for a press of one of the binding's key chords. Without it, the registering mechanism
  -- executes the binding itself and registers it for inspection and conflict checking.
  read run: ((Press) -> ())?,
  -- The broker runs `run` again for each repeat of a chord it matched, with the press marked as a repeat, while the
  -- binding still matches the chord, so the host's key repeat drives it. Without it, the broker consumes the repeats
  -- without running the binding. Only a binding with `run` repeats.
  read repeats: boolean?,
  -- The binding holds a reserved input, such as a recovery input, which the reservation then admits. Every input must be
  -- reserved.
  read recovery: boolean?,
  -- Whether the binding would do something now, such as an undo while there is a change to undo. A list that shows the user
  -- what to press leaves a binding out while this answers false. It changes neither when the binding applies nor what it
  -- does, and a binding without it is always offered. It runs often, so it only reads state.
  read offered: (() -> boolean)?,
}

export type Registration = {
  read id: string,
  -- Whether the binding holds its inputs. A refusal can begin after registration, when an entry earlier in desktop
  -- composition registers a conflicting binding, and can end when that binding goes.
  read accepted: (Registration) -> boolean,
  -- Whether the mechanism acts on the binding's inputs of the method now: the binding is accepted, its context is
  -- active for the method, no binding of a more specific context active for the method shadows it, and, for a binding
  -- with a mouse input, the host desktop does not have the mouse. A shadowing binding names the same control on the
  -- same hand, whatever its gesture.
  read applies: (Registration, Method) -> boolean,
  read dispose: (Registration) -> (),
}

-- The default appearance binding's input, which every context reserves for recovery whether or not its binding is
-- registered or enabled.
bindings.DEFAULT_APPEARANCE_HOLD = 1.5
bindings.DEFAULT_APPEARANCE = table.freeze {
  kind = 'controller',
  controls = table.freeze { 'thumbstick-press' },
  hands = table.freeze { 'left', 'right' },
  gestures = table.freeze { 'hold' },
  hold = bindings.DEFAULT_APPEARANCE_HOLD,
} :: ControllerInput

-- Where a reservation applies: in every context, or only while lunette runs the compiled-in safe mode.
export type Reservation = 'every-context' | 'safe-mode'

-- What a claim takes: the physical keys, or the mouse's buttons and wheel.
export type Route = 'keys' | 'mouse'

-- Whose a claimed route is. The host desktop's goes there whole, and lunette takes only the leader and what follows it.
-- While the keys are lunette's, its chords run, and every other key reaches no target. The mouse's presses are lunette's
-- where its own surface lies under the cursor, which receives them. Without a claim, lunette takes what its bindings
-- match and leaves the rest to the target.
export type Claim = 'host' | 'lunette'

export type ArmedListener = { read run: (boolean) -> () }

-- What changed: the listing, as when a binding joins, leaves, or is refused, or which contexts are active for an input
-- method.
export type Change = 'listing' | 'contexts'
export type ChangedListener = { read run: (Change) -> () }

-- Runs when a key reaches no target because the keys are lunette's and no chord takes it.
export type SwallowedListener = { read run: () -> () }

-- The inputs of one method as inspection reports them, with the label that names them.
export type Described = {
  read label: string,
  read inputs: { read [number]: Input },
}

export type Listed = {
  read id: string,
  -- The registering entry's id, or a native pseudo-entry id such as `native/capture`.
  read entry: string,
  read name: string,
  read title: string,
  read description: string,
  read context: Context,
  read subject: Subject,
  read availability: Availability?,
  read keyboardMouse: Described?,
  read controllers: Described?,
  read hands: Described?,
  -- Who executes the binding: the broker, the registering mechanism, or the native layer.
  read executor: 'broker' | 'mechanism' | 'native',
  read reserved: Reservation?,
  -- Why registration refused the binding, or nil for an accepted binding.
  read refused: string?,
}

export type Listing = {
  read contexts: { read [number]: ContextDescription },
  read availabilities: { read [number]: { read name: Availability, read title: string, read description: string } },
  read modifier: lunette.ModifierName,
  -- Every registration, accepted or refused, in desktop composition order, then the native bindings.
  read bindings: { read [number]: Listed },
}

export type Service = {
  read inspect: (Service) -> inspection.Snapshot,
  -- Lists what inspection reports with each binding's inputs and the context descriptions. Invokes no callbacks.
  read list: (Service) -> Listing,
  -- Whether the binding with the id would do something now through the input method: its spec offers it, and no binding
  -- of a more specific context shadows it. An owner that raises offers it, and an unknown id is not offered. A claim of
  -- the host desktop does not count, because the leader gets past it.
  read offered: (Service, string, Method) -> boolean,
  -- Raises for a malformed spec, or for a name that the entry already registered. A conflict does not raise: the
  -- registration is refused and reported.
  read register: (Service, Owner, Spec) -> Registration,
  -- Holds a context active for the input methods it names until the effect is disposed or the owner ends. Any number
  -- of owners can hold one context, and the always context is always active for every method. Raises for the always
  -- context, an empty list, or a name that is not a method.
  read enter: (Service, Owner, Context, { read [number]: Method }) -> plugin.Effect,
  -- Whether the context is active for the input method now.
  read entered: (Service, Context, Method) -> boolean,
  -- Whether the broker would run a binding of the context for this press now. A session that holds key routing asks it
  -- before it leaves a press to the broker.
  read runsIn: (Service, Context, Press) -> boolean,
  read onChanged: (Service, Owner, ChangedListener) -> plugin.Effect,
  -- Asks the owner, at each event, whether it claims the route now, and for whom. The first claim in composition order
  -- decides. An owner that raises claims nothing. While the payload context is active for the mouse, the mouse carries
  -- something of lunette's, and no claim takes it.
  read claims: (Service, Owner, Route, () -> Claim?) -> plugin.Effect,
  -- The claim on the route now.
  read claimed: (Service, Route) -> Claim?,
  read onSwallowed: (Service, Owner, SwallowedListener) -> plugin.Effect,
  -- Asks the owner, at each press of the leader that would arm lunette, whether it spends the press itself, such as to
  -- end a mode. A spent press arms nothing and reaches no target. An owner that raises spends nothing.
  read spendsLeader: (Service, Owner, () -> boolean) -> plugin.Effect,
  -- Whether the leader has armed lunette for the next chord or mouse gesture.
  read armed: (Service) -> boolean,
  read onArmed: (Service, Owner, ArmedListener) -> plugin.Effect,
  -- The chord modifiers that a mouse gesture counts as held now, which include the lunette modifier while armed.
  read modifiers: (Service) -> { [lunette.ModifierName]: boolean },
}

export type Capability = plugin.Capability<Service>

bindings.capability = plugin.capability<<Service>> { name = 'lunette/bindings', version = 11 }

return bindings
