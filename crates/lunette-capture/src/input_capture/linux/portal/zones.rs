//! Where the portal source places its barrier, and where it asks the host to
//! put the cursor when capture ends.
//!
//! The portal places a barrier on the top or left edge of its pixels and counts
//! both ends inclusively: a barrier on the right edge of a 1920 by 1080 zone at
//! the origin is `(1920, 0, 1920, 1079)`. A barrier must lie on the outside
//! boundary of the union of the zones and within one zone, so the source uses
//! the right edge of the rightmost zone.

/// One zone from `GetZones`: a logical screen area in the portal's coordinate
/// space.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Zone {
    pub width: u32,
    pub height: u32,
    pub x: i32,
    pub y: i32,
}

impl Zone {
    /// The centre of the zone, where a released cursor lands away from every
    /// edge, so capture does not activate again at once.
    pub(crate) fn centre(&self) -> (f64, f64) {
        (
            f64::from(self.x) + f64::from(self.width) / 2.0,
            f64::from(self.y) + f64::from(self.height) / 2.0,
        )
    }

    fn right(&self) -> i64 {
        i64::from(self.x) + i64::from(self.width)
    }

    const fn is_empty(&self) -> bool {
        self.width == 0 || self.height == 0
    }
}

/// A pointer barrier as the portal's inclusive `(x1, y1, x2, y2)`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Barrier {
    /// Nonzero, because the portal reserves zero for an undetermined barrier.
    pub id: u32,
    pub x1: i32,
    pub y1: i32,
    pub x2: i32,
    pub y2: i32,
}

/// The id of the source's only barrier.
pub(crate) const BARRIER_ID: u32 = 1;

/// The barrier and the zone that carries it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Placement {
    pub zone: Zone,
    pub barrier: Barrier,
}

/// Places a vertical barrier on the right edge of the rightmost zone, the zone
/// with the largest `x + width`, spanning that zone's full height. Of zones
/// whose right edges align, the topmost carries it.
///
/// `None` when no zone has an area, or when the edge lies outside the portal's
/// 32-bit coordinates.
pub(crate) fn place(zones: &[Zone]) -> Option<Placement> {
    let zone = zones
        .iter()
        .filter(|zone| !zone.is_empty())
        .max_by(|a, b| a.right().cmp(&b.right()).then(b.y.cmp(&a.y)))?;
    let x = i32::try_from(zone.right()).ok()?;
    let bottom = i32::try_from(i64::from(zone.y) + i64::from(zone.height) - 1).ok()?;
    Some(Placement {
        zone: *zone,
        barrier: Barrier {
            id: BARRIER_ID,
            x1: x,
            y1: zone.y,
            x2: x,
            y2: bottom,
        },
    })
}

#[cfg(test)]
mod tests {
    use pretty_assertions::assert_eq;
    use proptest::prelude::*;

    use super::*;

    const fn zone(x: i32, y: i32, width: u32, height: u32) -> Zone {
        Zone {
            width,
            height,
            x,
            y,
        }
    }

    const fn barrier(x: i32, y1: i32, y2: i32) -> Barrier {
        Barrier {
            id: BARRIER_ID,
            x1: x,
            y1,
            x2: x,
            y2,
        }
    }

    #[test]
    fn one_zone_carries_the_barrier_on_its_right_edge() {
        let only = zone(0, 0, 1920, 1080);
        assert_eq!(
            place(&[only]),
            Some(Placement {
                zone: only,
                barrier: barrier(1920, 0, 1079),
            })
        );
    }

    #[test]
    fn the_right_zone_of_a_side_by_side_pair_carries_it() {
        // The portal specification's own example of a right-edge barrier.
        let right = zone(1920, 0, 1920, 1080);
        let placement = place(&[zone(0, 0, 1920, 1080), right]);
        assert_eq!(
            placement,
            Some(Placement {
                zone: right,
                barrier: barrier(3840, 0, 1079),
            })
        );
    }

    #[test]
    fn the_rightmost_zone_wins_even_when_it_is_smaller_and_offset() {
        let laptop = zone(2560, 400, 1280, 800);
        let placement = place(&[laptop, zone(0, 0, 2560, 1440)]);
        assert_eq!(placement.map(|p| p.zone), Some(laptop));
        assert_eq!(placement.map(|p| p.barrier), Some(barrier(3840, 400, 1199)));
    }

    #[test]
    fn of_aligned_right_edges_the_topmost_zone_carries_it() {
        let top = zone(0, -1080, 1920, 1080);
        let placement = place(&[zone(0, 0, 1920, 1080), top, zone(0, 1080, 1920, 1080)]);
        assert_eq!(placement.map(|p| p.zone), Some(top));
        assert_eq!(placement.map(|p| p.barrier), Some(barrier(1920, -1080, -1)));
    }

    #[test]
    fn no_zone_or_only_empty_zones_place_nothing() {
        assert_eq!(place(&[]), None);
        assert_eq!(place(&[zone(0, 0, 0, 1080), zone(0, 0, 1920, 0)]), None);
    }

    #[test]
    fn an_empty_zone_further_right_is_skipped() {
        let real = zone(0, 0, 1920, 1080);
        assert_eq!(
            place(&[real, zone(5000, 0, 0, 1080)]).map(|p| p.zone),
            Some(real)
        );
    }

    #[test]
    fn an_edge_beyond_the_portal_coordinates_places_nothing() {
        assert_eq!(place(&[zone(i32::MAX, 0, 1, 1)]), None);
    }

    #[test]
    fn the_release_position_is_the_zone_centre() {
        assert_eq!(zone(1920, 100, 1280, 801).centre(), (2560.0, 500.5));
    }

    fn arbitrary_zone() -> impl Strategy<Value = Zone> {
        (-4000..4000_i32, -4000..4000_i32, 0..4000_u32, 0..4000_u32)
            .prop_map(|(x, y, width, height)| zone(x, y, width, height))
    }

    proptest! {
        #[test]
        fn the_barrier_is_vertical_on_the_outermost_right_edge_of_a_given_zone(
            zones in prop::collection::vec(arbitrary_zone(), 0..6),
        ) {
            let areas: Vec<Zone> = zones.iter().copied().filter(|z| z.width > 0 && z.height > 0).collect();
            let Some(placement) = place(&zones) else {
                prop_assert!(areas.is_empty());
                return Ok(());
            };
            let Placement { zone, barrier } = placement;
            prop_assert!(areas.contains(&zone));
            prop_assert_eq!(barrier.x1, barrier.x2);
            let outermost = areas.iter().map(|z| i64::from(z.x) + i64::from(z.width)).max();
            prop_assert_eq!(Some(i64::from(barrier.x1)), outermost);
            prop_assert_eq!(i64::from(barrier.x1), i64::from(zone.x) + i64::from(zone.width));
            prop_assert_eq!(barrier.y1, zone.y);
            prop_assert_eq!(i64::from(barrier.y2) - i64::from(barrier.y1) + 1, i64::from(zone.height));
            for other in &areas {
                if i64::from(other.x) + i64::from(other.width) == i64::from(barrier.x1) {
                    prop_assert!(other.y >= zone.y);
                }
            }
        }
    }
}
