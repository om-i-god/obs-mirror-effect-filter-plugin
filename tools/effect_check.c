/* effect_check — compiles mirror-filter.lua's shader in the real libobs, headless, and renders it.
 *
 * The SHADER string is read straight out of the .lua file, so this checks exactly what OBS compiles.
 * On Windows libobs-d3d11 runs it through the D3D11 compiler (stricter than OBS's GLSL translation on
 * macOS); on macOS libobs-opengl translates it to GLSL. Every mode is rendered over a test pattern and
 * checked: not blank, opaque, and the single-axis folds are symmetric about the mirror line.
 *
 *   effect_check <mirror-filter.lua> <out_dir>
 * macOS uses /Applications/OBS.app. Windows: run from OBS's bin/64bit with OBS_ROOT=<obs dir>. */
#include <obs.h>
#include <graphics/graphics.h>
#include <util/platform.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>

#define OBS_APP "/Applications/OBS.app/Contents"
#define W 320
#define H 180

static int fails;

#define CHECK(c, msg)                          \
	do {                                   \
		if (c) {                       \
			printf("ok   %s\n", msg);  \
		} else {                       \
			printf("FAIL %s\n", msg);  \
			fails++;               \
		}                              \
	} while (0)

static void log_handler(int lvl, const char *fmt, va_list args, void *p)
{
	(void)p;
	if (lvl > LOG_WARNING && !getenv("EC_VERBOSE"))
		return;
	char buf[8192];
	vsnprintf(buf, sizeof(buf), fmt, args);
	printf("%s\n", buf);
}

static char *read_shader(const char *lua)
{
	char *src = os_quick_read_utf8_file(lua);
	if (!src)
		return NULL;
	const char *open = "local SHADER = [[";
	char *a = strstr(src, open);
	if (!a)
		return NULL;
	a += strlen(open);
	if (*a == '\r')
		a++;
	if (*a == '\n') /* Lua drops the newline right after [[ */
		a++;
	char *b = strstr(a, "]]");
	if (!b)
		return NULL;
	*b = 0;
	char *out = bstrdup(a);
	bfree(src);
	return out;
}

struct look {
	const char *name;
	int mode, segments, wedge, depth, edge;
	float angle, tiles, ring, soft, rec_scale, rec_twist, src_zoom, src_rot, seam_w;
};

static const struct look looks[] = {
	{"0-left-to-right", 0, 6, 0, 1, 0, 0, 3, 0.25f, 0, 1.4f, 0, 1, 0, 0},
	{"1-right-to-left", 1, 6, 0, 1, 0, 0, 3, 0.25f, 0, 1.4f, 0, 1, 0, 0},
	{"2-top-to-bottom", 2, 6, 0, 1, 0, 0, 3, 0.25f, 0, 1.4f, 0, 1, 0, 0},
	{"3-bottom-to-top", 3, 6, 0, 1, 0, 0, 3, 0.25f, 0, 1.4f, 0, 1, 0, 0},
	{"4-quad", 4, 6, 0, 1, 0, 0, 3, 0.25f, 0, 1.4f, 0, 1, 0, 0},
	{"4-quad-angled-soft-seam", 4, 6, 0, 1, 0, 30, 3, 0.25f, 0.05f, 1.4f, 0, 1, 0, 0.01f},
	{"5-kaleidoscope-mirrored", 5, 8, 0, 1, 0, 0, 3, 0.25f, 0.02f, 1.4f, 0, 1, 0, 0.005f},
	{"5-kaleidoscope-rotated", 5, 5, 1, 1, 0, 10, 3, 0.25f, 0, 1.4f, 0, 1.2f, 20, 0},
	{"6-mirror-tile", 6, 6, 0, 1, 0, 0, 3, 0.25f, 0.02f, 1.4f, 0, 1, 0, 0.004f},
	{"7-triangle", 7, 6, 0, 1, 0, 15, 4, 0.25f, 0.02f, 1.4f, 0, 1, 0, 0.004f},
	{"8-tunnel", 8, 6, 0, 1, 0, 0, 3, 0.2f, 0.03f, 1.4f, 0, 1, 0, 0.004f},
	{"5-kaleidoscope-recursive", 5, 6, 0, 5, 0, 0, 3, 0.25f, 0, 1.5f, 25, 1, 0, 0},
	{"0-stretch-edges", 0, 6, 0, 1, 1, 0, 3, 0.25f, 0, 1.4f, 0, 0.5f, 0, 0},
	{"0-transparent-edges", 0, 6, 0, 1, 2, 0, 3, 0.25f, 0, 1.4f, 0, 0.5f, 0, 0},
};

static void set_f(gs_effect_t *e, const char *n, float v)
{
	gs_eparam_t *p = gs_effect_get_param_by_name(e, n);
	if (!p) {
		printf("FAIL missing param %s\n", n);
		fails++;
		return;
	}
	gs_effect_set_float(p, v);
}

static void set_i(gs_effect_t *e, const char *n, int v)
{
	gs_eparam_t *p = gs_effect_get_param_by_name(e, n);
	if (!p) {
		printf("FAIL missing param %s\n", n);
		fails++;
		return;
	}
	gs_effect_set_int(p, v);
}

static int draw(gs_effect_t *e, gs_texture_t *tex, const char *name, const char *out, uint8_t *px);

/* renders one look into px (W*H*4 RGBA); writes out/<name>.ppm */
static int render(gs_effect_t *e, gs_texture_t *tex, const struct look *l, const char *out, uint8_t *px)
{
	set_i(e, "mode", l->mode);
	set_f(e, "pivot_x", 0.5f);
	set_f(e, "pivot_y", 0.5f);
	set_f(e, "angle", l->angle);
	set_f(e, "aspect", (float)W / H);
	set_i(e, "segments", l->segments);
	set_i(e, "wedge", l->wedge);
	set_f(e, "tiles", l->tiles);
	set_f(e, "ring", l->ring);
	set_f(e, "soft", l->soft);
	set_i(e, "depth", l->depth);
	set_f(e, "rec_scale", l->rec_scale);
	set_f(e, "rec_twist", l->rec_twist);
	set_f(e, "src_zoom", l->src_zoom);
	set_f(e, "src_rot", l->src_rot);
	set_f(e, "src_x", 0);
	set_f(e, "src_y", 0);
	set_i(e, "edge", l->edge);
	set_f(e, "seam_w", l->seam_w);
	set_f(e, "px", 1.0f / H);
	struct vec4 seam;
	vec4_set(&seam, 1, 1, 1, 1);
	gs_effect_set_vec4(gs_effect_get_param_by_name(e, "seam_color"), &seam);
	gs_effect_set_texture(gs_effect_get_param_by_name(e, "image"), tex);
	return draw(e, tex, l->name, out, px);
}

/* draws tex through e's Draw technique into px (W*H*4 RGBA); writes out/<name>.ppm */
static int draw(gs_effect_t *e, gs_texture_t *tex, const char *name, const char *out, uint8_t *px)
{
	int ok = 0;
	gs_texrender_t *tr = gs_texrender_create(GS_RGBA, GS_ZS_NONE);
	gs_stagesurf_t *stage = gs_stagesurface_create(W, H, GS_RGBA);
	if (gs_texrender_begin(tr, W, H)) {
		struct vec4 clear;
		vec4_zero(&clear);
		gs_clear(GS_CLEAR_COLOR, &clear, 0, 0);
		gs_ortho(0, (float)W, 0, (float)H, -100, 100);
		gs_blend_state_push();
		gs_reset_blend_state();
		gs_enable_blending(false);
		gs_set_cull_mode(GS_NEITHER);
		while (gs_effect_loop(e, "Draw"))
			gs_draw_sprite(tex, 0, W, H);
		gs_blend_state_pop();
		gs_texrender_end(tr);
		gs_stage_texture(stage, gs_texrender_get_texture(tr));
		uint8_t *data;
		uint32_t ls;
		if (gs_stagesurface_map(stage, &data, &ls)) {
			for (int y = 0; y < H; y++)
				memcpy(px + y * W * 4, data + y * ls, W * 4);
			gs_stagesurface_unmap(stage);
			ok = 1;
		}
	}
	gs_stagesurface_destroy(stage);
	gs_texrender_destroy(tr);
	if (!ok)
		return 0;
	char path[1200];
	snprintf(path, sizeof(path), "%s/%s.ppm", out, name);
	FILE *f = fopen(path, "wb");
	if (f) {
		fprintf(f, "P6\n%d %d\n255\n", W, H);
		for (int i = 0; i < W * H; i++)
			fwrite(px + i * 4, 1, 3, f);
		fclose(f);
	}
	return 1;
}

static const uint8_t *at(const uint8_t *px, int x, int y)
{
	return px + (y * W + x) * 4;
}

static int diff(const uint8_t *a, const uint8_t *b)
{
	int d = 0;
	for (int i = 0; i < 3; i++)
		d += abs((int)a[i] - (int)b[i]);
	return d;
}

/* mean colour difference between each pixel and its mirror across the vertical (axis 0) or horizontal centre line */
static double asym(const uint8_t *px, int axis)
{
	double s = 0;
	int n = 0;
	for (int y = 4; y < H - 4; y += 3)
		for (int x = 4; x < W - 4; x += 3) {
			const uint8_t *m = axis == 0 ? at(px, W - 1 - x, y) : at(px, x, H - 1 - y);
			s += diff(at(px, x, y), m);
			n++;
		}
	return s / n;
}

/* how many distinct-ish colours the frame has: a dead shader gives one */
static int variety(const uint8_t *px)
{
	int seen[512] = {0}, n = 0;
	for (int i = 0; i < W * H; i += 7) {
		const uint8_t *c = px + i * 4;
		int k = (c[0] >> 5) << 6 | (c[1] >> 5) << 3 | (c[2] >> 5);
		if (!seen[k]++)
			n++;
	}
	return n;
}

int main(int argc, char **argv)
{
	if (argc < 3) {
		fprintf(stderr, "usage: %s mirror-filter.lua out_dir\n", argv[0]);
		return 2;
	}
	const char *lua = argv[1], *out = argv[2];
	base_set_log_handler(log_handler, NULL);
	char *shader = read_shader(lua);
	if (!shader) {
		printf("FAIL could not find local SHADER = [[ ... ]] in %s\n", lua);
		return 1;
	}
	os_mkdirs(out);
	char cfg[1024];
	snprintf(cfg, sizeof(cfg), "%s/obs-config", out);
	os_mkdirs(cfg);
	if (!obs_startup("en-US", cfg, NULL)) {
		printf("FAIL obs_startup\n");
		return 1;
	}
#ifdef _WIN32
	const char *root = getenv("OBS_ROOT");
	if (!root) {
		printf("FAIL: set OBS_ROOT to the OBS folder (the one containing bin/ and data/)\n");
		return 1;
	}
	char dp[1024];
	snprintf(dp, sizeof(dp), "%s/data/libobs/", root);
	obs_add_data_path(dp);
#else
	obs_add_data_path(OBS_APP "/Frameworks/libobs.framework/Versions/A/Resources/");
#endif
	struct obs_video_info vi = {0};
#ifdef _WIN32
	vi.graphics_module = "libobs-d3d11";
#else
	vi.graphics_module = OBS_APP "/Frameworks/libobs-opengl.dylib";
#endif
	vi.fps_num = 30;
	vi.fps_den = 1;
	vi.base_width = vi.output_width = W;
	vi.base_height = vi.output_height = H;
	vi.output_format = VIDEO_FORMAT_NV12;
	vi.colorspace = VIDEO_CS_709;
	vi.range = VIDEO_RANGE_PARTIAL;
	vi.scale_type = OBS_SCALE_BICUBIC;
	vi.gpu_conversion = true;
	if (obs_reset_video(&vi) != OBS_VIDEO_SUCCESS) {
		printf("FAIL obs_reset_video\n");
		return 1;
	}

	/* test pattern: red ramps left to right, green top to bottom, blue checker; no symmetry of its own */
	uint8_t *pat = malloc(W * H * 4);
	for (int y = 0; y < H; y++)
		for (int x = 0; x < W; x++) {
			uint8_t *c = pat + (y * W + x) * 4;
			c[0] = (uint8_t)(x * 255 / (W - 1));
			c[1] = (uint8_t)(y * 255 / (H - 1));
			c[2] = ((x / 20 + y / 20) & 1) ? 200 : 40;
			c[3] = 255;
		}
	uint8_t *px = malloc(W * H * 4);

	obs_enter_graphics();
	printf("graphics: %s\n", gs_get_device_name());
	char *err = NULL;
	gs_effect_t *e = gs_effect_create(shader, "mirror_filter", &err);
	CHECK(e != NULL, "shader compiles");
	if (!e) {
		printf("%s\n", err ? err : "(no error text)");
		obs_leave_graphics();
		return 1;
	}
	const uint8_t *planes[1] = {pat};
	gs_texture_t *tex = gs_texture_create(W, H, GS_RGBA, 1, planes, 0);

	/* control: the test pattern through OBS's own default effect, to tell a harness fault from a shader fault */
	gs_effect_t *base = obs_get_base_effect(OBS_EFFECT_DEFAULT);
	gs_effect_set_texture(gs_effect_get_param_by_name(base, "image"), tex);
	CHECK(draw(base, tex, "control-default-effect", out, px) && variety(px) >= 8 && at(px, W / 2, H / 2)[3] == 255,
	      "control: the test pattern draws through OBS's default effect");
	printf("control centre pixel %d %d %d %d\n", at(px, W / 2, H / 2)[0], at(px, W / 2, H / 2)[1], at(px, W / 2, H / 2)[2],
	       at(px, W / 2, H / 2)[3]);

	for (size_t i = 0; i < sizeof(looks) / sizeof(looks[0]); i++) {
		const struct look *l = &looks[i];
		char msg[256];
		if (!render(e, tex, l, out, px)) {
			snprintf(msg, sizeof(msg), "%s: rendered", l->name);
			CHECK(0, msg);
			continue;
		}
		int v = variety(px);
		snprintf(msg, sizeof(msg), "%s: not blank (%d colour bins)", l->name, v);
		CHECK(v >= 8, msg);
		if (l->edge == 2) {
			snprintf(msg, sizeof(msg), "%s: outside the source is transparent, inside opaque", l->name);
			CHECK(at(px, 2, 2)[3] == 0 && at(px, W / 2 + 10, H / 2)[3] == 255, msg);
		} else {
			snprintf(msg, sizeof(msg), "%s: opaque everywhere", l->name);
			CHECK(at(px, 0, 0)[3] == 255 && at(px, W - 1, H - 1)[3] == 255 && at(px, W / 2, H / 2)[3] == 255, msg);
		}
		if (l->mode <= 3 && l->angle == 0 && l->edge != 2) {
			double a = asym(px, l->mode <= 1 ? 0 : 1);
			snprintf(msg, sizeof(msg), "%s: symmetric about the mirror line (mean diff %.1f)", l->name, a);
			CHECK(a < 6, msg);
		}
		if (l->mode == 4 && l->angle == 0) {
			double a = asym(px, 0) + asym(px, 1);
			snprintf(msg, sizeof(msg), "%s: symmetric on both axes (mean diff %.1f)", l->name, a);
			CHECK(a < 12, msg);
		}
	}
	/* left-to-right shows the left half on both sides: its right edge is the source's left edge (low red) */
	render(e, tex, &looks[0], out, px);
	CHECK(at(px, W - 3, H / 2)[0] < 40, "left-to-right: right edge is the source's left edge");
	render(e, tex, &looks[1], out, px);
	CHECK(at(px, 2, H / 2)[0] > 215, "right-to-left: left edge is the source's right edge");

	gs_texture_destroy(tex);
	gs_effect_destroy(e);
	obs_leave_graphics();
	free(pat);
	free(px);
	bfree(shader);
	obs_shutdown();
	printf(fails ? "%d FAILED\n" : "all passed\n", fails);
	return fails ? 1 : 0;
}
