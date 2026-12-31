// Thin layer over fontconfig, FreeType and HarfBuzz: open a font, shape a line and
// rasterize a glyph. The caches, the memory limits and the layout live in Blood.
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <ft2build.h>
#include FT_FREETYPE_H
#include FT_ADVANCES_H
#include FT_MULTIPLE_MASTERS_H
#include FT_OUTLINE_H
#include <fontconfig/fontconfig.h>
#include <hb-ft.h>
#include <hb.h>
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

// The three libraries are opened with dlopen the first time a font is needed. Linked in, they brought fourteen more
// along, and `bloodshell ipc`, which a keyboard shortcut runs and never draws, spent most of its time loading them.
#define FONTCONFIG(X) \
    X(FcCharSetAddChar) X(FcCharSetCreate) X(FcCharSetDestroy) X(FcCharSetHasChar) X(FcConfigSubstitute) \
    X(FcDefaultSubstitute) X(FcFini) X(FcFontMatch) X(FcPatternAddBool) X(FcPatternAddCharSet) X(FcPatternAddInteger) \
    X(FcPatternAddString) X(FcPatternCreate) X(FcPatternDestroy) X(FcPatternGetBool) X(FcPatternGetCharSet) \
    X(FcPatternGetInteger) X(FcPatternGetString) X(FcWeightFromOpenType)
#define FREETYPE(X) \
    X(FT_Done_Face) X(FT_Get_Char_Index) X(FT_Init_FreeType) X(FT_Load_Glyph) X(FT_MulFix) X(FT_New_Face) \
    X(FT_Outline_Embolden) X(FT_Outline_Translate) X(FT_Render_Glyph) X(FT_Select_Size) X(FT_Set_Char_Size)
#define HARFBUZZ(X) \
    X(hb_buffer_add_utf8) X(hb_buffer_clear_contents) X(hb_buffer_create) X(hb_buffer_destroy) X(hb_buffer_get_glyph_infos) \
    X(hb_buffer_get_glyph_positions) X(hb_buffer_guess_segment_properties) X(hb_font_destroy) \
    X(hb_ft_font_changed) X(hb_ft_font_create_referenced) X(hb_ft_font_set_load_flags) X(hb_shape)
#define POINTER(f) static __typeof__(f) *p_##f;
FONTCONFIG(POINTER) FREETYPE(POINTER) HARFBUZZ(POINTER)

static int load(void) {
    static int tried;
    if (tried++) return -1;
    void *lib;
    const char *name;
#define OPEN(so) if (!(lib = dlopen(name = so, RTLD_NOW | RTLD_LOCAL))) goto missing;
#define FIND(f) if (!(p_##f = (__typeof__(f) *)dlsym(lib, #f))) { name = #f; goto missing; }
    OPEN("libfontconfig.so.1") FONTCONFIG(FIND)
    OPEN("libfreetype.so.6") FREETYPE(FIND)
    OPEN("libharfbuzz.so.0") HARFBUZZ(FIND)
    return 0;
missing:
    fprintf(stderr, "bloodshell: there is no text: %s is missing\n", name);
    return -1;
}

#define FcCharSetAddChar p_FcCharSetAddChar
#define FcCharSetCreate p_FcCharSetCreate
#define FcCharSetDestroy p_FcCharSetDestroy
#define FcCharSetHasChar p_FcCharSetHasChar
#define FcConfigSubstitute p_FcConfigSubstitute
#define FcDefaultSubstitute p_FcDefaultSubstitute
#define FcFini p_FcFini
#define FcFontMatch p_FcFontMatch
#define FcPatternAddBool p_FcPatternAddBool
#define FcPatternAddCharSet p_FcPatternAddCharSet
#define FcPatternAddInteger p_FcPatternAddInteger
#define FcPatternAddString p_FcPatternAddString
#define FcPatternCreate p_FcPatternCreate
#define FcPatternDestroy p_FcPatternDestroy
#define FcPatternGetBool p_FcPatternGetBool
#define FcPatternGetCharSet p_FcPatternGetCharSet
#define FcPatternGetInteger p_FcPatternGetInteger
#define FcPatternGetString p_FcPatternGetString
#define FcWeightFromOpenType p_FcWeightFromOpenType
#define FT_Done_Face p_FT_Done_Face
#define FT_Get_Char_Index p_FT_Get_Char_Index
#define FT_Init_FreeType p_FT_Init_FreeType
#define FT_Load_Glyph p_FT_Load_Glyph
#define FT_MulFix p_FT_MulFix
#define FT_New_Face p_FT_New_Face
#define FT_Outline_Embolden p_FT_Outline_Embolden
#define FT_Outline_Translate p_FT_Outline_Translate
#define FT_Render_Glyph p_FT_Render_Glyph
#define FT_Select_Size p_FT_Select_Size
#define FT_Set_Char_Size p_FT_Set_Char_Size
#define hb_buffer_add_utf8 p_hb_buffer_add_utf8
#define hb_buffer_clear_contents p_hb_buffer_clear_contents
#define hb_buffer_create p_hb_buffer_create
#define hb_buffer_destroy p_hb_buffer_destroy
#define hb_buffer_get_glyph_infos p_hb_buffer_get_glyph_infos
#define hb_buffer_get_glyph_positions p_hb_buffer_get_glyph_positions
#define hb_buffer_guess_segment_properties p_hb_buffer_guess_segment_properties
#define hb_font_destroy p_hb_font_destroy
#define hb_ft_font_changed p_hb_ft_font_changed
#define hb_ft_font_create_referenced p_hb_ft_font_create_referenced
#define hb_ft_font_set_load_flags p_hb_ft_font_set_load_flags
#define hb_shape p_hb_shape

#define MAX_FONTS 48
typedef struct { FT_Face face; hb_font_t *hb; int32_t size; int embolden; float shrink; char *path; int index; } Font;
static Font fonts[MAX_FONTS];
static FT_Library ft;
static hb_buffer_t *buf;
static uint32_t font_wakes;

// Opens the file again if `bs_fonts_rest` closed it. A slot of the list is taken if it has a path.
static int awake(Font *f) {
    if (f->face) return 1;
    if (!f->path || FT_New_Face(ft, f->path, f->index, &f->face)) { f->face = NULL; return 0; }
    f->size = -1;
    f->shrink = 0;
    font_wakes += 1;
    return 1;
}
// Closes the files. What was already drawn stays in Blood's caches, so a bar at rest needs none of them, and the next
// new text opens only its own.
void bs_fonts_rest(void) {
    for (int i = 0; i < MAX_FONTS; i++) {
        Font *f = &fonts[i];
        if (f->hb) hb_font_destroy(f->hb);
        if (f->face) FT_Done_Face(f->face);
        f->hb = NULL;
        f->face = NULL;
        f->size = -1;
        f->shrink = 0;
    }
    if (buf) hb_buffer_destroy(buf);
    buf = NULL;
    // fontconfig reads its cache again, in about 5 ms, if another font is ever needed.
    if (ft) FcFini();
}

static int32_t open_pattern(FcPattern *m, int want_weight) {
    FcChar8 *path;
    int index = 0, weight = FC_WEIGHT_REGULAR;
    if (FcPatternGetString(m, FC_FILE, 0, &path) != FcResultMatch) return -1;
    FcPatternGetInteger(m, FC_INDEX, 0, &index);
    FcPatternGetInteger(m, FC_WEIGHT, 0, &weight);
    int embolden = want_weight >= FC_WEIGHT_DEMIBOLD && weight < FC_WEIGHT_MEDIUM;
    for (int i = 0; i < MAX_FONTS; i++) {
        Font *f = &fonts[i];
        if (f->path) {
            if (f->index == index && f->embolden == embolden && strcmp(f->path, (char *)path) == 0) return i;
            continue;
        }
        if (FT_New_Face(ft, (char *)path, index, &f->face)) { f->face = NULL; return -1; }
        if (!(f->path = strdup((char *)path))) { FT_Done_Face(f->face); f->face = NULL; return -1; }
        f->index = index;
        f->embolden = embolden;
        f->size = -1;
        font_wakes += 1;
        return i;
    }
    return -1;
}

// Opens the best font for the family. A `cp` other than 0 requires that it has that character. With the
// family «emoji» only a color font qualifies.
int32_t bs_font_open(const uint8_t *family, size_t n, int32_t weight, int32_t italic, uint32_t cp) {
    char name[256];
    if (n > 255) n = 255;
    memcpy(name, family, n); name[n] = 0;
    if (!ft && (load() || FT_Init_FreeType(&ft))) { ft = NULL; return -1; }
    FcPattern *p = FcPatternCreate();
    int fc_weight = FcWeightFromOpenType(weight);
    FcPatternAddString(p, FC_FAMILY, (FcChar8 *)name);
    FcPatternAddInteger(p, FC_WEIGHT, fc_weight);
    FcPatternAddInteger(p, FC_SLANT, italic ? FC_SLANT_ITALIC : FC_SLANT_ROMAN);
    int emoji = strcmp(name, "emoji") == 0;
    FcPatternAddBool(p, emoji ? FC_COLOR : FC_SCALABLE, FcTrue);
    if (cp) {
        FcCharSet *cs = FcCharSetCreate();
        FcCharSetAddChar(cs, cp);
        FcPatternAddCharSet(p, FC_CHARSET, cs);
        FcCharSetDestroy(cs);
    }
    FcConfigSubstitute(NULL, p, FcMatchPattern);
    FcDefaultSubstitute(p);
    FcResult r;
    int32_t id = -1;
    FcPattern *m = FcFontMatch(NULL, p, &r);
    if (m) {
        FcCharSet *cs;
        int has = !cp || (FcPatternGetCharSet(m, FC_CHARSET, 0, &cs) == FcResultMatch && FcCharSetHasChar(cs, cp));
        FcBool color = FcFalse;
        if (emoji && (FcPatternGetBool(m, FC_COLOR, 0, &color) != FcResultMatch || !color)) has = 0;
        if (has) id = open_pattern(m, fc_weight);
        FcPatternDestroy(m);
    }
    FcPatternDestroy(p);
    return id;
}

// Size in 1/64 of a device pixel.
static int set_size(Font *f, int32_t size) {
    if (f->size == size) return 0;
    if (FT_Set_Char_Size(f->face, size, size, 72, 72)) {
        if (!f->face->num_fixed_sizes) return -1;
        int best = 0;
        for (int i = 1; i < f->face->num_fixed_sizes; i++)
            if (f->face->available_sizes[i].y_ppem > f->face->available_sizes[best].y_ppem) best = i;
        if (FT_Select_Size(f->face, best)) return -1;
        f->shrink = (float)size / (float)f->face->available_sizes[best].y_ppem;
    }
    f->size = size;
    if (f->hb) hb_ft_font_changed(f->hb);
    return 0;
}

typedef struct { int32_t ascent, descent, height; } Metrics;  // 26.6
int32_t bs_font_metrics(int32_t id, int32_t size, Metrics *m) {
    Font *f = &fonts[id];
    if (!awake(f) || set_size(f, size)) return -1;
    // `size->metrics` comes rounded to whole pixels; with small text that makes the line taller.
    if (FT_IS_SCALABLE(f->face)) {
        m->ascent = (int32_t)FT_MulFix(f->face->ascender, f->face->size->metrics.y_scale);
        m->descent = (int32_t)-FT_MulFix(f->face->descender, f->face->size->metrics.y_scale);
    } else {
        m->ascent = (int32_t)f->face->size->metrics.ascender;
        m->descent = (int32_t)-f->face->size->metrics.descender;
    }
    m->height = (int32_t)f->face->size->metrics.height;
    return 0;
}
int32_t bs_font_has(int32_t id, uint32_t cp) { return awake(&fonts[id]) && FT_Get_Char_Index(fonts[id].face, cp) != 0; }
uint32_t bs_font_wakes(void) { return font_wakes; }

// Writes 5 integers per glyph: id, byte position, advance, dx, dy (26.6). Returns how many.
int32_t bs_shape(int32_t id, int32_t size, const uint8_t *text, size_t n, int32_t tnum, int32_t *out, size_t cap) {
    Font *f = &fonts[id];
    if (!awake(f) || set_size(f, size)) return -1;
    if (!f->hb) {
        f->hb = hb_ft_font_create_referenced(f->face);
        hb_ft_font_set_load_flags(f->hb, FT_LOAD_TARGET_LIGHT);
    }
    if (!buf) buf = hb_buffer_create();
    hb_buffer_clear_contents(buf);
    hb_buffer_add_utf8(buf, (const char *)text, (int)n, 0, (int)n);
    hb_buffer_guess_segment_properties(buf);
    hb_feature_t feat = {HB_TAG('t', 'n', 'u', 'm'), 1, 0, (unsigned)-1};
    hb_shape(f->hb, buf, &feat, tnum ? 1 : 0);
    unsigned count;
    hb_glyph_info_t *info = hb_buffer_get_glyph_infos(buf, &count);
    hb_glyph_position_t *pos = hb_buffer_get_glyph_positions(buf, &count);
    if (count * 5 > cap) count = (unsigned)(cap / 5);
    for (unsigned i = 0; i < count; i++) {
        out[i * 5] = (int32_t)info[i].codepoint;
        out[i * 5 + 1] = (int32_t)info[i].cluster;
        // An image font (emoji) comes in a single size: it is shrunk to the request.
        out[i * 5 + 2] = f->shrink > 0 ? (int32_t)((float)pos[i].x_advance * f->shrink) : pos[i].x_advance;
        out[i * 5 + 3] = pos[i].x_offset;
        out[i * 5 + 4] = pos[i].y_offset;
    }
    return (int32_t)count;
}

typedef struct { int32_t w, h, left, top, color; } GlyphBox;
// Rasterizes and leaves the bitmap in FreeType; bs_glyph_copy hands it over. `sub` is the x fraction in 1/64.
int32_t bs_glyph(int32_t id, int32_t size, uint32_t gid, int32_t sub, GlyphBox *g) {
    Font *f = &fonts[id];
    if (!awake(f) || set_size(f, size)) return -1;
    if (FT_Load_Glyph(f->face, gid, FT_LOAD_TARGET_LIGHT | FT_LOAD_COLOR)) return -1;
    FT_GlyphSlot s = f->face->glyph;
    if (s->format == FT_GLYPH_FORMAT_OUTLINE) {
        if (f->embolden) FT_Outline_Embolden(&s->outline, size / 24);
        if (sub) FT_Outline_Translate(&s->outline, sub, 0);
        if (FT_Render_Glyph(s, FT_RENDER_MODE_NORMAL)) return -1;
    }
    *g = (GlyphBox){(int32_t)s->bitmap.width, (int32_t)s->bitmap.rows, s->bitmap_left, s->bitmap_top,
                    s->bitmap.pixel_mode == FT_PIXEL_MODE_BGRA};
    if (s->bitmap.pixel_mode != FT_PIXEL_MODE_GRAY && !g->color) g->w = g->h = 0;
    if (f->shrink > 0 && g->color) {
        g->w = (int32_t)((float)g->w * f->shrink + 0.5f);
        g->h = (int32_t)((float)g->h * f->shrink + 0.5f);
        g->left = (int32_t)((float)g->left * f->shrink);
        g->top = (int32_t)((float)g->top * f->shrink + 0.5f);
    }
    return 0;
}
// Shrinks an emoji by averaging the source pixels that fall in each destination pixel.
static int32_t copy_small(const FT_Bitmap *b, float k, uint8_t *out, size_t cap) {
    unsigned w = (unsigned)((float)b->width * k + 0.5f), h = (unsigned)((float)b->rows * k + 0.5f);
    if (cap < (size_t)w * h * 4) return -1;
    for (unsigned y = 0; y < h; y++) {
        unsigned y0 = y * b->rows / h, y1 = (y + 1) * b->rows / h;
        for (unsigned x = 0; x < w; x++) {
            unsigned x0 = x * b->width / w, x1 = (x + 1) * b->width / w, sum[4] = {0}, n = 0;
            for (unsigned j = y0; j < y1 || j == y0; j++)
                for (unsigned i = x0; i < x1 || i == x0; i++, n++)
                    for (int c = 0; c < 4; c++) sum[c] += b->buffer[(long)j * b->pitch + i * 4 + (unsigned)c];
            for (int c = 0; c < 4; c++) *out++ = (uint8_t)(sum[c] / n);
        }
    }
    return 0;
}

int32_t bs_glyph_copy(int32_t id, uint8_t *out, size_t cap) {
    FT_Bitmap *b = &fonts[id].face->glyph->bitmap;
    if (fonts[id].shrink > 0 && b->pixel_mode == FT_PIXEL_MODE_BGRA) return copy_small(b, fonts[id].shrink, out, cap);
    size_t row = b->width * (b->pixel_mode == FT_PIXEL_MODE_BGRA ? 4u : 1u);
    if (cap < row * b->rows) return -1;
    for (unsigned y = 0; y < b->rows; y++) memcpy(out + y * row, b->buffer + (long)y * b->pitch, row);
    return 0;
}
