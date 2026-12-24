-- The battery levels the wrist menu shows, for the devices that report one.

local battery = {}

export type Reading = {
  -- 'H' for the headset, or 'L' or 'R' for a hand's controller.
  read name: string,
  -- The charge from 0 to 1.
  read level: number,
  read charging: boolean,
}

-- Seconds between reads. A read can query the headset runtime's service, and charge changes slowly.
battery.INTERVAL = 10
-- The charge at or below which a battery that is not charging reads as low.
battery.LOW = 0.2

local DEVICES: { { read device: Device, read name: string } } = {
  { device = 'head', name = 'H' },
  { device = 'hand/left', name = 'L' },
  { device = 'hand/right', name = 'R' },
}

-- A session without the headset module reads no batteries.
function battery.read(headset: HeadsetModule?): { Reading }
  local readings: { Reading } = {}
  if not headset then
    return readings
  end
  for _, entry in DEVICES do
    local level, charging = headset.getBattery(entry.device)
    if level then
      table.insert(readings, { name = entry.name, level = level, charging = charging == true })
    end
  end
  return readings
end

-- A trailing plus marks a charging battery, so its state does not rest on colour.
function battery.text(reading: Reading): string
  return string.format('%s %d%%%s', reading.name, math.round(reading.level * 100), if reading.charging then '+' else '')
end

-- The colour role of a reading's meter.
function battery.color(reading: Reading): 'success' | 'danger' | 'accent'
  if reading.charging then
    return 'success'
  end
  return if reading.level <= battery.LOW then 'danger' else 'accent'
end

return battery
