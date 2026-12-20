//! Linux-only: the event nodes that appear in and leave the device directory,
//! as inotify reports them.
//!
//! udev applies a node's permissions after the kernel creates it, so a node
//! that refuses access when it appears may open once its attributes change.
//! Both changes therefore count as the node appearing.

use std::fmt;

/// The inotify events the source watches the directory for.
pub(crate) const WATCH_MASK: u32 =
    libc::IN_CREATE | libc::IN_ATTRIB | libc::IN_MOVED_TO | libc::IN_DELETE | libc::IN_MOVED_FROM;

/// The name of an event node: `event` followed by its number.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub(crate) struct NodeName(String);

impl NodeName {
    /// The node a directory entry names, or `None` for an entry that is not an
    /// event node, such as `mice` or the `by-id` directory.
    pub(crate) fn parse(name: &[u8]) -> Option<Self> {
        let number = name.strip_prefix(b"event")?;
        if number.is_empty() || !number.iter().all(u8::is_ascii_digit) {
            return None;
        }
        // Prefix and digits are ASCII, so the conversion cannot fail.
        String::from_utf8(name.to_vec()).ok().map(Self)
    }

    pub(crate) fn as_str(&self) -> &str {
        &self.0
    }
}

impl fmt::Display for NodeName {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

/// A change to the directory's event nodes.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum NodeChange {
    /// A node appeared, or its attributes changed so that it may now open.
    Appeared(NodeName),
    Removed(NodeName),
    /// The kernel's queue overflowed and changes were lost, so the directory is
    /// read again.
    Rescan,
    /// The watch ended because the directory went away, so devices that
    /// appear later are not found.
    Unwatched,
}

/// Appends the changes a buffer of `inotify_event` records describes. The
/// kernel writes whole records, so a truncated one ends the buffer.
pub(crate) fn parse(mut buffer: &[u8], changes: &mut Vec<NodeChange>) {
    while let Some((record, rest)) = split_record(buffer) {
        buffer = rest;
        changes.extend(change(record.mask, record.name));
    }
}

/// The fixed part of a record: `wd`, `mask`, `cookie`, and `len`.
const HEADER_BYTES: usize = size_of::<libc::inotify_event>();

struct Record<'a> {
    mask: u32,
    name: &'a [u8],
}

fn split_record(buffer: &[u8]) -> Option<(Record<'_>, &[u8])> {
    let header = buffer.get(..HEADER_BYTES)?;
    let field = |offset: usize| -> Option<u32> {
        let bytes = header.get(offset..offset + 4)?;
        Some(u32::from_ne_bytes(bytes.try_into().ok()?))
    };
    let mask = field(4)?;
    let length = usize::try_from(field(12)?).ok()?;
    let end = HEADER_BYTES.checked_add(length)?;
    let padded = buffer.get(HEADER_BYTES..end)?;
    // The name is padded with nul bytes to an aligned length.
    let name = padded.split(|byte| *byte == 0).next().unwrap_or_default();
    Some((Record { mask, name }, buffer.get(end..)?))
}

fn change(mask: u32, name: &[u8]) -> Option<NodeChange> {
    if mask & libc::IN_Q_OVERFLOW != 0 {
        return Some(NodeChange::Rescan);
    }
    if mask & libc::IN_IGNORED != 0 {
        return Some(NodeChange::Unwatched);
    }
    if mask & libc::IN_ISDIR != 0 {
        return None;
    }
    let node = NodeName::parse(name)?;
    if mask & (libc::IN_DELETE | libc::IN_MOVED_FROM) != 0 {
        Some(NodeChange::Removed(node))
    } else if mask & (libc::IN_CREATE | libc::IN_ATTRIB | libc::IN_MOVED_TO) != 0 {
        Some(NodeChange::Appeared(node))
    } else {
        None
    }
}

#[cfg(test)]
mod tests {
    use pretty_assertions::assert_eq;

    use super::*;

    /// Encodes one record as the kernel writes it, with its name padded to a
    /// multiple of the header's alignment.
    fn record(mask: u32, name: &str) -> Vec<u8> {
        let padded = if name.is_empty() {
            0
        } else {
            (name.len() + 1).next_multiple_of(4)
        };
        let mut bytes = Vec::new();
        bytes.extend(1_i32.to_ne_bytes());
        bytes.extend(mask.to_ne_bytes());
        bytes.extend(0_u32.to_ne_bytes());
        bytes.extend(u32::try_from(padded).unwrap_or_default().to_ne_bytes());
        bytes.extend(name.as_bytes());
        bytes.resize(HEADER_BYTES + padded, 0);
        bytes
    }

    fn node(name: &str) -> NodeName {
        NodeName::parse(name.as_bytes()).unwrap_or_else(|| NodeName(String::new()))
    }

    fn changes(buffer: &[u8]) -> Vec<NodeChange> {
        let mut changes = Vec::new();
        parse(buffer, &mut changes);
        changes
    }

    #[test]
    fn only_event_nodes_have_names() {
        assert_eq!(
            NodeName::parse(b"event12").map(|name| name.0),
            Some("event12".to_owned())
        );
        for other in [
            &b"event"[..],
            b"mice",
            b"mouse0",
            b"js0",
            b"by-id",
            b"event1a",
            b"xevent1",
        ] {
            assert_eq!(NodeName::parse(other), None);
        }
    }

    #[test]
    fn creation_attribute_changes_and_moves_in_are_appearances() {
        let mut buffer = record(libc::IN_CREATE, "event4");
        buffer.extend(record(libc::IN_ATTRIB, "event4"));
        buffer.extend(record(libc::IN_MOVED_TO, "event5"));
        assert_eq!(
            changes(&buffer),
            [
                NodeChange::Appeared(node("event4")),
                NodeChange::Appeared(node("event4")),
                NodeChange::Appeared(node("event5")),
            ]
        );
    }

    #[test]
    fn deletion_and_moves_out_are_removals() {
        let mut buffer = record(libc::IN_DELETE, "event4");
        buffer.extend(record(libc::IN_MOVED_FROM, "event5"));
        assert_eq!(
            changes(&buffer),
            [
                NodeChange::Removed(node("event4")),
                NodeChange::Removed(node("event5")),
            ]
        );
    }

    #[test]
    fn other_entries_and_directories_are_skipped() {
        let mut buffer = record(libc::IN_CREATE, "mouse2");
        buffer.extend(record(libc::IN_CREATE | libc::IN_ISDIR, "event9"));
        buffer.extend(record(libc::IN_CREATE, "event3"));
        assert_eq!(changes(&buffer), [NodeChange::Appeared(node("event3"))]);
    }

    #[test]
    fn an_overflow_rescans_and_a_lost_watch_is_reported() {
        let mut buffer = record(libc::IN_Q_OVERFLOW, "");
        buffer.extend(record(libc::IN_IGNORED, ""));
        assert_eq!(
            changes(&buffer),
            [NodeChange::Rescan, NodeChange::Unwatched]
        );
    }

    #[test]
    fn a_truncated_record_ends_the_buffer() {
        let mut buffer = record(libc::IN_CREATE, "event1");
        let second = record(libc::IN_CREATE, "event2");
        buffer.extend(&second[..second.len() - 3]);
        assert_eq!(changes(&buffer), [NodeChange::Appeared(node("event1"))]);
        assert_eq!(changes(&buffer[..HEADER_BYTES - 1]), []);
    }
}
