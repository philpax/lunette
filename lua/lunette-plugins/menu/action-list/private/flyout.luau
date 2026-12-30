-- Decides when a submenu opens and closes from where the pointers are, frame by frame.

local flyout = {}

-- Seconds a pointer rests on a row before its submenu opens, so passing over the row does not.
flyout.OPEN_DELAY = 0.15
-- Seconds no pointer is on the row or its submenu before it closes, which covers the crossing between them.
flyout.CLOSE_DELAY = 0.4

export type Pointing = {
  -- The submenu row a pointer is on.
  read row: string?,
  -- Whether a pointer is on the open submenu.
  read inside: boolean,
  -- Whether a pointer is on another row of the menu.
  read elsewhere: boolean,
}

export type State = {
  read open: string?,
  -- The row a pointer is resting on before its submenu opens, and for how long.
  read candidate: string?,
  read dwell: number,
  read away: number,
  -- A press opened the submenu and no pointer has reached it yet. A fingertip lifts off the menu on its way there, so
  -- only another row closes it until it arrives.
  read held: boolean,
  -- A dismissed submenu's row, which does not open it again until the pointer has left it.
  read blocked: string?,
}

flyout.closed = table.freeze { dwell = 0, away = 0, held = false } :: State

function flyout.press(id: string): State
  return { open = id, dwell = 0, away = 0, held = true }
end

function flyout.dismiss(state: State): State
  return { dwell = 0, away = 0, held = false, blocked = state.open }
end

function flyout.step(state: State, pointing: Pointing, dt: number): State
  local row = pointing.row
  local blocked = if row == state.blocked then state.blocked else nil
  if blocked and row == blocked then
    return { dwell = 0, away = 0, held = false, blocked = blocked }
  end
  local candidate: string? = nil
  local dwell = 0
  if row and row ~= state.open and not pointing.inside then
    candidate = row
    dwell = if state.candidate == row then state.dwell + dt else 0
    if dwell >= flyout.OPEN_DELAY then
      return { open = row, dwell = 0, away = 0, held = false }
    end
  end
  local open = state.open
  if not open then
    return { candidate = candidate, dwell = dwell, away = 0, held = false }
  end
  local held = state.held and not pointing.inside
  local stays = pointing.inside or row == open or (held and not pointing.elsewhere and row == nil)
  local away = if stays then 0 else state.away + dt
  if away >= flyout.CLOSE_DELAY then
    return { candidate = candidate, dwell = dwell, away = 0, held = false }
  end
  return { open = open, candidate = candidate, dwell = dwell, away = away, held = held }
end

return flyout
