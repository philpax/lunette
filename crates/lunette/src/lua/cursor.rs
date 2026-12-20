//! The cursor a seat's pointer shows, as Lua reads it.
//!
//! The cursor is a value read each frame, not a handle. An image's texture
//! comes from the ledger as a window's does and rotates with the client's
//! buffers, so a consumer reads the cursor again each frame rather than keeping
//! the texture.

use lunette_compositor::protocol::{CursorImage, SeatCursor};
use mlua::{IntoLua, Lua, Value};

use crate::{
    lua::{
        LuaTexture, Session,
        declarations::{AliasSpec, Aliased, Type, Typed, variant},
        values::MaybeTexture,
        window::{Crop, answer},
    },
    texture::{Alpha, TextureRef},
};

/// The cursor a seat's pointer shows this frame, built as a read-only table.
#[derive(Debug)]
pub(crate) struct SeatCursorValue(Value);

impl SeatCursorValue {
    pub(crate) fn new<T: LuaTexture>(
        lua: &Lua,
        session: &Session<T>,
        cursor: &SeatCursor,
    ) -> mlua::Result<Self> {
        let table = lua.create_table()?;
        match cursor {
            SeatCursor::Hidden => table.set("kind", "hidden")?,
            SeatCursor::Default => table.set("kind", "default")?,
            SeatCursor::Image(image) => {
                table.set("kind", "image")?;
                set_image(lua, session, &table, image)?;
            }
        }
        table.set_readonly(true);
        Ok(Self(Value::Table(table)))
    }
}

/// Fills an image cursor's fields, with this frame's texture where the ledger
/// has one.
fn set_image<T: LuaTexture>(
    lua: &Lua,
    session: &Session<T>,
    table: &mlua::Table,
    image: &CursorImage,
) -> mlua::Result<()> {
    let generation = session.generation();
    let reference = TextureRef::new(image.surface, generation);
    let (MaybeTexture(texture), opaque) = session.with_textures(|textures| {
        let texture = answer(lua, textures.lookup(reference, generation))?;
        let opaque = textures
            .describe(image.surface)
            .is_some_and(|description| description.alpha == Alpha::Opaque);
        Ok::<_, mlua::Error>((texture, opaque))
    })?;
    let crop = image.source_crop;
    table.set("id", image.surface.get())?;
    table.set("width", image.size.width)?;
    table.set("height", image.size.height)?;
    table.set("hotspotX", image.hotspot.x)?;
    table.set("hotspotY", image.hotspot.y)?;
    table.set(
        "crop",
        Crop {
            x: crop.left(),
            y: crop.top(),
            width: crop.right() - crop.left(),
            height: crop.bottom() - crop.top(),
        },
    )?;
    table.set("texture", texture)?;
    table.set("opaque", opaque)?;
    Ok(())
}

impl IntoLua for SeatCursorValue {
    fn into_lua(self, _: &Lua) -> mlua::Result<Value> {
        Ok(self.0)
    }
}

impl Typed for SeatCursorValue {
    fn luau() -> Type {
        Type::Named("SeatCursor")
    }
}

impl Aliased for SeatCursorValue {
    const ALIAS: AliasSpec = AliasSpec {
        doc: "The cursor a seat's pointer shows, as the client under it requested. `hidden`: the \
              client hides it, or its cursor surface has no content. `default`: the compositor's \
              own cursor, which a seat shows until a client sets a cursor and while its pointer is \
              over no client. `image`: the client draws it. The image has \
              its surface's `id`, its size in surface coordinates, the hotspot that sits at the \
              pointer as an offset from its top-left corner, the part of the texture it shows, \
              this frame's texture or `false` when the frame has none, and whether the fourth \
              pixel component is padding.",
        name: Self::luau,
        definition: |_| {
            Type::Union(vec![
                variant("hidden", []),
                variant("default", []),
                variant(
                    "image",
                    [
                        ("id", Type::NUMBER),
                        ("width", Type::NUMBER),
                        ("height", Type::NUMBER),
                        ("hotspotX", Type::NUMBER),
                        ("hotspotY", Type::NUMBER),
                        ("crop", Crop::luau()),
                        ("texture", MaybeTexture::luau()),
                        ("opaque", Type::BOOLEAN),
                    ],
                ),
            ])
        },
    };
}
