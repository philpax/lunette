use pretty_assertions::assert_eq;

use super::*;

#[test]
fn compose_matches_recursive_preorder_for_a_nested_tree() {
    let mut actual = nested_tree();
    let mut oracle = nested_tree();
    let changed = compare_compose(&mut actual, &mut oracle, 1, (0.1234, -0.9876));
    assert_eq!(ids(&changed), vec![1, 2, 4, 7, 5, 3, 6, 8]);
}

#[test]
fn compose_matches_recursive_preorder_for_a_wide_tree() {
    let mut parents = vec![None];
    for _ in 0..128 {
        let branch = NodeId::try_from(parents.len() + 1).expect("the fixture fits in NodeId");
        parents.extend([Some(1), Some(branch), Some(branch)]);
    }
    let mut actual = compose_tree(&parents);
    let mut oracle = compose_tree(&parents);
    let changed = compare_compose(&mut actual, &mut oracle, 1, (-0.002, 0.005));
    assert_eq!(ids(&changed), (1..=385).collect::<Vec<_>>());
}

#[test]
fn compose_matches_recursive_preorder_for_a_deep_tree() {
    let parents: Vec<_> = std::iter::once(None).chain((1..512).map(Some)).collect();
    let mut actual = compose_tree(&parents);
    let mut oracle = compose_tree(&parents);
    let changed = compare_compose(&mut actual, &mut oracle, 1, (0.01, -0.02));
    assert_eq!(ids(&changed), (1..=512).collect::<Vec<_>>());
    assert!(compare_compose(&mut actual, &mut oracle, 1, (0.01, -0.02)).is_empty());
}

#[test]
fn compose_reports_a_single_node_once_and_appends_to_existing_changes() {
    let mut actual = compose_tree(&[None]);
    let mut oracle = compose_tree(&[None]);
    let changed = compare_compose(&mut actual, &mut oracle, 1, (0.25, -0.5));
    assert_eq!(ids(&changed), vec![1]);
    assert!(compare_compose(&mut actual, &mut oracle, 1, (0.25, -0.5)).is_empty());

    actual.nodes.get_mut(&1).expect("the node exists").reported = None;
    oracle.nodes.get_mut(&1).expect("the node exists").reported = None;
    let mut actual_changed = changed.clone();
    let mut oracle_changed = changed.clone();
    actual.compose(1, 0.25, -0.5, &mut actual_changed);
    recursive_compose(&mut oracle, 1, 0.25, -0.5, &mut oracle_changed);
    assert_eq!(ids(&actual_changed), vec![1, 1]);
    assert_placements(&actual_changed, &oracle_changed);
    assert_reports(&actual, &oracle);
}

fn nested_tree() -> Tree {
    compose_tree(&[
        None,
        Some(1),
        Some(1),
        Some(2),
        Some(2),
        Some(3),
        Some(4),
        Some(3),
    ])
}

fn compose_tree(parents: &[Option<NodeId>]) -> Tree {
    let mut tree = tree();
    for (index, &parent) in parents.iter().enumerate() {
        let id = NodeId::try_from(index + 1).expect("the fixture fits in NodeId");
        let mut node = Node::new(Content::Box, Style::default());
        node.parent = parent;
        node.layout.location.x = (id % 7) as f32 * 0.1 - 0.3;
        node.layout.location.y = (id % 5) as f32 * -0.03 + 0.01;
        node.layout.size.width = id as f32 * 0.001 + 0.002;
        node.layout.size.height = id as f32 * 0.003 + 0.004;
        node.transform = Transform {
            rotation: id as f32 * -0.125,
            scale: id as f32 * 0.0625 + 0.5,
        };
        tree.nodes.insert(id, node);
        if let Some(parent) = parent {
            tree.nodes
                .get_mut(&parent)
                .expect("the parent precedes its child")
                .children
                .push(id);
        }
    }
    tree
}

fn compare_compose(
    actual: &mut Tree,
    oracle: &mut Tree,
    root: NodeId,
    origin: (f32, f32),
) -> Vec<Placement> {
    let mut actual_changed = Vec::new();
    let mut oracle_changed = Vec::new();
    actual.compose(root, origin.0, origin.1, &mut actual_changed);
    recursive_compose(oracle, root, origin.0, origin.1, &mut oracle_changed);
    assert_placements(&actual_changed, &oracle_changed);
    assert_reports(actual, oracle);
    actual_changed
}
