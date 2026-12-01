//! What the game asks of its images, for the Vulkan trace (`CS2METAL_VULKAN_TRACE`):
//! each kind of image it creates (format, size, samples, usage, flags, and the
//! formats it may be viewed as) and each kind of view it takes of them. Read to
//! tell which render targets MoltenVK gives a usage that costs Apple's lossless
//! compression (`docs/LOSSLESS_COMPRESSION_MEASUREMENT_2026-12-01.md`).

use std::collections::HashMap;
use std::sync::Mutex;

/// `VK_STRUCTURE_TYPE_IMAGE_FORMAT_LIST_CREATE_INFO`.
pub(crate) const IMAGE_FORMAT_LIST_CREATE_INFO: u32 = 1_000_147_000;

/// Bytes of a `VkImageCreateInfo`.
pub(crate) const IMAGE_CREATE_INFO: usize = 88;
/// Bytes of a `VkImageViewCreateInfo`.
pub(crate) const IMAGE_VIEW_CREATE_INFO: usize = 80;

/// The parts of a `VkImageCreateInfo` that decide how the driver makes it.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub(crate) struct ImageKind {
    pub flags: u32,
    pub image_type: u32,
    pub format: u32,
    pub extent: (u32, u32, u32),
    pub mip_levels: u32,
    pub array_layers: u32,
    pub samples: u32,
    pub tiling: u32,
    pub usage: u32,
    /// The formats of a `VkImageFormatListCreateInfo` chained to it, if any.
    pub view_formats: Option<Vec<u32>>,
}

fn word(bytes: &[u8], at: usize) -> Option<u32> {
    let b = bytes.get(at..at + 4)?;
    Some(u32::from_ne_bytes([b[0], b[1], b[2], b[3]]))
}

/// Reads a `VkImageCreateInfo` given as its bytes; `None` if they are short.
pub(crate) fn image_kind(info: &[u8], view_formats: Option<Vec<u32>>) -> Option<ImageKind> {
    Some(ImageKind {
        flags: word(info, 16)?,
        image_type: word(info, 20)?,
        format: word(info, 24)?,
        extent: (word(info, 28)?, word(info, 32)?, word(info, 36)?),
        mip_levels: word(info, 40)?,
        array_layers: word(info, 44)?,
        samples: word(info, 48)?,
        tiling: word(info, 52)?,
        usage: word(info, 56)?,
        view_formats,
    })
}

/// The parts of a `VkImageViewCreateInfo` that matter here.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub(crate) struct ViewKind {
    pub view_type: u32,
    pub format: u32,
    pub aspect_mask: u32,
}

/// Reads a `VkImageViewCreateInfo` given as its bytes, and the image it views.
pub(crate) fn view_kind(info: &[u8]) -> Option<(u64, ViewKind)> {
    let image = u64::from(word(info, 24)?) | (u64::from(word(info, 28)?) << 32);
    Some((
        image,
        ViewKind {
            view_type: word(info, 32)?,
            format: word(info, 36)?,
            aspect_mask: word(info, 56)?,
        },
    ))
}

/// Whether MoltenVK, at the pinned commit, gives an image of this kind
/// `MTLTextureUsagePixelFormatView` or `MTLTextureUsageShaderWrite`, either of
/// which may cost Apple's lossless compression (MVKPixelFormats.mm,
/// `getMTLTextureUsage`). Only the cases the game can reach are named.
pub(crate) fn costly_usage(kind: &ImageKind) -> Vec<&'static str> {
    const TRANSFER_SRC: u32 = 0x1;
    const SAMPLED: u32 = 0x4;
    const STORAGE: u32 = 0x8;
    const INPUT_ATTACHMENT: u32 = 0x80;
    const MUTABLE_FORMAT: u32 = 0x8;
    let mut found = Vec::new();
    if kind.usage & STORAGE != 0 {
        found.push("ShaderWrite (storage)");
    }
    let depth_stencil = matches!(kind.format, 127..=130);
    if depth_stencil
        && kind.format != 127
        && kind.usage & (TRANSFER_SRC | SAMPLED | STORAGE | INPUT_ATTACHMENT) != 0
    {
        found.push("PixelFormatView (depth+stencil read)");
    }
    // MoltenVK needs no reinterpretation for a list of the format and its
    // sRGB or linear twin (compatibleAsLinearOrSRGB).
    let listed_twins = kind.view_formats.as_ref().is_some_and(|f| {
        f.iter()
            .all(|&v| v == kind.format || srgb_twin(v) == Some(kind.format))
    });
    if !depth_stencil && kind.flags & MUTABLE_FORMAT != 0 && !listed_twins {
        found.push("PixelFormatView (mutable format)");
    }
    found
}

/// The sRGB or linear twin of an 8-bit colour format, as Vulkan numbers them.
pub(crate) fn srgb_twin(format: u32) -> Option<u32> {
    match format {
        37 => Some(43),
        43 => Some(37),
        44 => Some(50),
        50 => Some(44),
        51 => Some(57),
        57 => Some(51),
        _ => None,
    }
}

/// `VK_DESCRIPTOR_TYPE_STORAGE_IMAGE`.
pub(crate) const STORAGE_IMAGE: u32 = 3;

/// Bytes of a `VkDescriptorUpdateTemplateEntry`.
pub(crate) const TEMPLATE_ENTRY: usize = 32;

/// The storage-image entries of a descriptor update template: where each
/// `VkDescriptorImageInfo` sits in the data the game hands over, and how many.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct StorageEntry {
    pub offset: u64,
    pub stride: u64,
    pub count: u32,
}

/// Reads the storage-image entries of a template's entries, given as bytes.
pub(crate) fn storage_entries(entries: &[u8]) -> Vec<StorageEntry> {
    entries
        .chunks_exact(TEMPLATE_ENTRY)
        .filter_map(|e| {
            let count = word(e, 8)?;
            let kind = word(e, 12)?;
            let offset = u64::from(word(e, 16)?) | (u64::from(word(e, 20)?) << 32);
            let stride = u64::from(word(e, 24)?) | (u64::from(word(e, 28)?) << 32);
            (kind == STORAGE_IMAGE).then_some(StorageEntry {
                offset,
                stride,
                count,
            })
        })
        .collect()
}

static TEMPLATES: Mutex<Option<HashMap<u64, Vec<StorageEntry>>>> = Mutex::new(None);
static VIEWS: Mutex<Option<HashMap<u64, u64>>> = Mutex::new(None);

/// Records a template's storage-image entries.
pub(crate) fn note_template(template: u64, entries: Vec<StorageEntry>) {
    if let Ok(mut t) = TEMPLATES.lock() {
        t.get_or_insert_with(HashMap::new).insert(template, entries);
    }
}

/// The storage-image entries of a template.
pub(crate) fn template_storage(template: u64) -> Vec<StorageEntry> {
    TEMPLATES
        .lock()
        .ok()
        .and_then(|t| t.as_ref().and_then(|t| t.get(&template).cloned()))
        .unwrap_or_default()
}

/// Records which image a view shows.
pub(crate) fn note_view_image(view: u64, image: u64) {
    if let Ok(mut v) = VIEWS.lock() {
        v.get_or_insert_with(HashMap::new).insert(view, image);
    }
}

/// A view bound as a storage image: the line to log the first time an image
/// kind is so bound.
pub(crate) fn note_storage_view(view: u64) -> Option<String> {
    let image = VIEWS.lock().ok()?.as_ref()?.get(&view).copied()?;
    let mut seen = SEEN.lock().ok()?;
    let seen = seen.get_or_insert_with(Seen::default);
    let kind = seen.images.get(&image)?.clone();
    seen.storage_bound.insert(kind.clone()).then(|| {
        format!(
            "cs2metal: image bound as storage: format {} {}x{} samples {} usage {:#x}",
            kind.format, kind.extent.0, kind.extent.1, kind.samples, kind.usage
        )
    })
}

/// The kinds of image seen so far and how many of each, and each image's kind.
#[derive(Default)]
pub(crate) struct Seen {
    kinds: HashMap<ImageKind, u64>,
    images: HashMap<u64, ImageKind>,
    views: HashMap<(u32, ViewKind), u64>,
    storage_bound: std::collections::HashSet<ImageKind>,
}

static SEEN: Mutex<Option<Seen>> = Mutex::new(None);

/// Records an image the driver made; returns the line to log the first time a
/// kind of image is seen.
pub(crate) fn note_image(handle: u64, kind: ImageKind) -> Option<String> {
    let mut seen = SEEN.lock().ok()?;
    let seen = seen.get_or_insert_with(Seen::default);
    seen.images.insert(handle, kind.clone());
    let count = seen.kinds.entry(kind.clone()).or_insert(0);
    *count += 1;
    (*count == 1).then(|| describe(&kind))
}

/// Records a view; returns the line to log the first time a kind of view of a
/// kind of image is seen.
pub(crate) fn note_view(image: u64, view: ViewKind) -> Option<String> {
    let mut seen = SEEN.lock().ok()?;
    let seen = seen.get_or_insert_with(Seen::default);
    let image_format = seen.images.get(&image).map(|k| k.format)?;
    let count = seen.views.entry((image_format, view)).or_insert(0);
    *count += 1;
    (*count == 1).then(|| {
        format!(
            "cs2metal: image view: image format {image_format}, view format {}, type {}, aspect {:#x}",
            view.format, view.view_type, view.aspect_mask
        )
    })
}

/// Forgets a destroyed image.
pub(crate) fn forget_image(handle: u64) {
    if let Ok(mut seen) = SEEN.lock() {
        if let Some(seen) = seen.as_mut() {
            seen.images.remove(&handle);
        }
    }
}

fn describe(kind: &ImageKind) -> String {
    let costly = costly_usage(kind);
    format!(
        "cs2metal: image kind: format {} {}x{}x{} mips {} layers {} samples {} tiling {} usage {:#x} flags {:#x} view formats {:?}{}",
        kind.format,
        kind.extent.0,
        kind.extent.1,
        kind.extent.2,
        kind.mip_levels,
        kind.array_layers,
        kind.samples,
        kind.tiling,
        kind.usage,
        kind.flags,
        kind.view_formats,
        if costly.is_empty() {
            String::new()
        } else {
            format!(" -> {}", costly.join(", "))
        }
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn info(format: u32, usage: u32, flags: u32) -> Vec<u8> {
        let mut b = vec![0u8; IMAGE_CREATE_INFO];
        let mut put = |at: usize, v: u32| b[at..at + 4].copy_from_slice(&v.to_ne_bytes());
        put(16, flags);
        put(20, 1);
        put(24, format);
        put(28, 1920);
        put(32, 1080);
        put(36, 1);
        put(40, 1);
        put(44, 1);
        put(48, 1);
        put(56, usage);
        b
    }

    #[test]
    fn a_short_structure_is_not_read() {
        assert_eq!(image_kind(&[0u8; 40], None), None);
        assert_eq!(view_kind(&[0u8; 30]), None);
    }

    #[test]
    fn a_sampled_depth_stencil_target_gets_a_pixel_format_view() {
        // D32_SFLOAT_S8_UINT, depth attachment and sampled.
        let kind = image_kind(&info(130, 0x20 | 0x4, 0), None).expect("whole");
        assert_eq!(kind.extent, (1920, 1080, 1));
        assert_eq!(
            costly_usage(&kind),
            vec!["PixelFormatView (depth+stencil read)"]
        );
        // Depth only (D32_SFLOAT) does not.
        let depth_only = image_kind(&info(126, 0x20 | 0x4, 0), None).expect("whole");
        assert!(costly_usage(&depth_only).is_empty());
        // A depth+stencil target only drawn into does not either.
        let drawn = image_kind(&info(130, 0x20, 0), None).expect("whole");
        assert!(costly_usage(&drawn).is_empty());
    }

    #[test]
    fn storage_and_unlisted_mutable_formats_are_named() {
        let storage = image_kind(&info(97, 0x10 | 0x8, 0), None).expect("whole");
        assert_eq!(costly_usage(&storage), vec!["ShaderWrite (storage)"]);
        let mutable = image_kind(&info(37, 0x10, 0x8), None).expect("whole");
        assert_eq!(
            costly_usage(&mutable),
            vec!["PixelFormatView (mutable format)"]
        );
        let listed = image_kind(&info(37, 0x10, 0x8), Some(vec![37])).expect("whole");
        assert!(costly_usage(&listed).is_empty());
    }

    #[test]
    fn a_list_of_srgb_twins_needs_no_reinterpretation() {
        let listed = image_kind(&info(43, 0x10, 0x8), Some(vec![43, 37])).expect("whole");
        assert!(costly_usage(&listed).is_empty());
        let unlisted = image_kind(&info(50, 0x10, 0x8), None).expect("whole");
        assert_eq!(
            costly_usage(&unlisted),
            vec!["PixelFormatView (mutable format)"]
        );
    }

    #[test]
    fn storage_entries_are_read_from_a_template() {
        let mut e = vec![0u8; 2 * TEMPLATE_ENTRY];
        let mut put = |at: usize, v: u32| e[at..at + 4].copy_from_slice(&v.to_ne_bytes());
        put(8, 2);
        put(12, 1); // a combined image sampler: not storage
        put(TEMPLATE_ENTRY + 8, 3);
        put(TEMPLATE_ENTRY + 12, STORAGE_IMAGE);
        put(TEMPLATE_ENTRY + 16, 48);
        put(TEMPLATE_ENTRY + 24, 24);
        assert_eq!(
            storage_entries(&e),
            vec![StorageEntry {
                offset: 48,
                stride: 24,
                count: 3
            }]
        );
        assert!(storage_entries(&e[..20]).is_empty());
    }

    #[test]
    fn each_kind_is_reported_once_and_views_name_their_image_format() {
        let kind = image_kind(&info(130, 0x24, 0), None).expect("whole");
        assert!(note_image(0xabc0, kind.clone()).is_some());
        assert!(note_image(0xabc8, kind).is_none());
        let mut v = vec![0u8; IMAGE_VIEW_CREATE_INFO];
        v[24..32].copy_from_slice(&0xabc0u64.to_ne_bytes());
        v[32..36].copy_from_slice(&1u32.to_ne_bytes());
        v[36..40].copy_from_slice(&130u32.to_ne_bytes());
        v[56..60].copy_from_slice(&2u32.to_ne_bytes());
        let (image, view) = view_kind(&v).expect("whole");
        let line = note_view(image, view).expect("first");
        assert!(line.contains("image format 130, view format 130"));
        assert!(note_view(image, view).is_none());
        forget_image(0xabc0);
        assert!(note_view(0xabc0, view).is_none());
    }
}
