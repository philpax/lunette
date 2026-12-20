//! Textured is a marker that stands for a Luau type no value carries, and
//! [`variant`] builds one member of a union that its `kind` discriminates.
//!
//! Everything else comes from [`lunette_luau`]: the leaves, the containers, and
//! the tuples are stated once there, and a handle's name comes from the
//! [`Typed`] impl that its `handle!` block generates.

use lunette_luau::{Parameter, Type, Typed};

use crate::lua::declarations::{AliasSpec, Aliased};

/// The receiver of a method reached through the union of the handles that carry
/// pixels.
#[derive(Clone, Copy, Debug)]
pub struct Textured;

impl Typed for Textured {
    fn luau() -> Type {
        Type::Named("Textured")
    }
}

impl Aliased for Textured {
    const ALIAS: AliasSpec = AliasSpec {
        doc: "The handles that carry pixels. A caller with one and no interest in which reads the \
              fields both have and calls `getTexture`, which is why that method names this as its \
              receiver on both.",
        name: Self::luau,
        definition: |handles| {
            // A handle carries pixels exactly when one of its methods names
            // this as its receiver, as `getTexture` does. A third such handle
            // joins the union by declaring that method.
            let marker = Textured::luau();
            Type::Union(
                handles
                    .iter()
                    .filter(|handle| {
                        handle.methods.iter().any(|method| {
                            matches!(
                                &method.ty,
                                Type::Function { receiver: Some(receiver), .. }
                                    if **receiver == marker
                            )
                        })
                    })
                    .map(|handle| Type::Named(handle.spec.name))
                    .collect(),
            )
        },
    };
}

/// One member of a union discriminated by its `kind`: a record of the `kind`
/// literal and the member's own fields.
pub(crate) fn variant(
    kind: &'static str,
    fields: impl IntoIterator<Item = (&'static str, Type)>,
) -> Type {
    Type::Record(
        std::iter::once(Parameter {
            name: "kind",
            ty: Type::Literal(kind),
        })
        .chain(fields.into_iter().map(|(name, ty)| Parameter { name, ty }))
        .collect(),
    )
}
