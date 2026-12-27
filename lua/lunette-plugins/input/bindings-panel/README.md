# Bindings panel

The `desktop/bindings` entry lists the mouse and keyboard bindings on a panel in VR. It reads the bindings service's listing, so the panel shows the inputs that the configuration chose and the bindings of every plugin that runs, and it changes when a binding joins, leaves, or is refused. It leaves out refused bindings, bindings that exist only in the desktop simulator or in safe mode, and the keys that act inside a toolkit panel. A binding appears by its registered title, and by its input in a short form; the [bindings reference](../../../../docs/users/bindings/README.md) states both in full.

Outside a manipulation, the columns hold the mouse gestures, the chords that act on a panel, and the chords that act on the session. While the mouse or the keyboard manipulates a panel, they hold the bindings of the contexts that are active then, so a drag shows no key that only a keyboard manipulation takes. A press that moves nothing, a wheel notch, and a nudge end before the panel would change. The panel keeps its size in every view. It changes one column in each frame, because the change follows the start of a grab, when a long frame would show.

A status line states whether host input capture holds the mouse and keyboard and how to start or end it, and names what the keys go to. The keys go to lunette while a manipulation holds key routing or a [claim](../../../lunette-contracts/docs/input.md#claims-on-the-keys-and-the-mouse) gives them to it.

The panel is open at the first start. The toggle binding, the wrist menu action, and the panel's close button open and close it, and the entry saves which it is. It opens low ahead of the head and faces it, below the line from a controller held at the waist to the titlebars ahead, and placement memory returns it to where a grab leaves it. The panel is passive, so the mouse moving over it leaves keyboard focus where it is.

[Options](config.luau) · [Contract](../../../lunette-contracts/bindings.luau) · [Bindings](../../../../docs/users/bindings/desktop/bindings.md) · [Workflow](../../../../docs/users/desktop-configuration.md#list-of-bindings)
