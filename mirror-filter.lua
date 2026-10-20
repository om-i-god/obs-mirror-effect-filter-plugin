-- mirror-filter.lua
-- A mirror / kaleidoscope video filter for OBS.
-- Tools -> Scripts -> "+" -> pick this file.
-- Then: right-click any source -> Filters -> "+" -> Mirror

obs = obslua

local SHADER = [[
uniform float4x4 ViewProj;
uniform texture2d image;

uniform int    mode;
uniform float  pivot_x;
uniform float  pivot_y;
uniform float  angle;        // degrees
uniform float  aspect;       // width / height
uniform int    segments;     // kaleidoscope only
uniform int    wedge;        // kaleidoscope: 0 = mirrored, 1 = rotated
uniform float  tiles;        // mirror tile count / triangle size
uniform float  ring;         // tunnel ring radius, in frame heights
uniform float  soft;         // seam softness, in frame heights
uniform int    depth;        // recursive folds, 1 = off
uniform float  rec_scale;
uniform float  rec_twist;    // degrees
uniform float  src_zoom;
uniform float  src_rot;      // degrees
uniform float  src_x;
uniform float  src_y;
uniform int    edge;         // 0 = reflect, 1 = stretch, 2 = transparent
uniform float  seam_w;       // seam line width, in frame heights
uniform float  px;           // one pixel, in frame heights
uniform float4 seam_color;

sampler_state textureSampler {
	Filter    = Linear;
	AddressU  = Clamp;
	AddressV  = Clamp;
};

struct VertData {
	float4 pos : POSITION;
	float2 uv  : TEXCOORD0;
};

VertData VSDefault(VertData v_in)
{
	VertData vert_out;
	vert_out.pos = mul(float4(v_in.pos.xyz, 1.0), ViewProj);
	vert_out.uv  = v_in.uv;
	return vert_out;
}

float2 rotate(float2 p, float deg)
{
	float t = deg * 0.017453292;
	float s = sin(t);
	float c = cos(t);
	return float2(p.x * c - p.y * s, p.x * s + p.y * c);
}

// abs(x) with the corner at zero rounded off over +-k, so a fold blends
// instead of creasing. Identical to abs(x) outside that band.
float sabs(float x, float k)
{
	float a = abs(x);
	if (a >= k) return a;
	return 0.5 * (x * x / k + k);
}

// Triangle wave, period 2, range [0,1]: x on [0,1], 2 - x on [1,2].
// This is a fold repeated forever; k rounds its corners like sabs.
float tri(float x, float k)
{
	x = abs(x);
	x = x - 2.0 * floor(x * 0.5);   // fmod, but portable to GLSL
	x = min(x, 2.0 - x);
	return 1.0 - sabs(1.0 - sabs(x, k), k);
}

// Distance from x to the nearest integer.
float near_int(float x)
{
	return abs(x - floor(x + 0.5));
}

// Fold an arbitrary coordinate back into [0,1] by reflection, so a fold that
// lands off the frame shows a mirrored image instead of a blank pixel.
float2 fold_uv(float2 uv)
{
	return float2(tri(uv.x, 0.0), tri(uv.y, 0.0));
}

float4 PSMirror(VertData v_in) : TARGET
{
	float2 pivot  = float2(pivot_x, pivot_y);
	float2 asp    = float2(aspect, 1.0);
	float2 centre = pivot;        // the folded point is sampled around this
	float  d      = 100000.0;     // distance to the nearest seam
	float  k      = 1.0;          // how much recursion has magnified p

	// into aspect-corrected space centred on the mirror line, rotated so
	// the mirror line lies on the vertical axis
	float2 p = rotate((v_in.uv - pivot) * asp, -angle);

	// recursive folds: mirror both axes, twist, and expand away from a fixed
	// point, before the mode's own fold
	for (int i = 1; i < 8; i++) {
		if (i >= depth) break;
		p = rotate(abs(p), rec_twist);
		p = (p - float2(0.3, 0.3)) * rec_scale + float2(0.3, 0.3);
		k = k * rec_scale;
	}

	if (mode <= 4) {
		float2 q = p;
		if (mode == 0) p.x = -sabs(q.x, soft);   // left  -> right
		if (mode == 1) p.x =  sabs(q.x, soft);   // right -> left
		if (mode == 2) p.y = -sabs(q.y, soft);   // top   -> bottom
		if (mode == 3) p.y =  sabs(q.y, soft);   // bottom-> top
		if (mode == 4) p = -float2(sabs(q.x, soft), sabs(q.y, soft));   // quad
		if (mode == 0 || mode == 1) d = abs(q.x);
		if (mode == 2 || mode == 3) d = abs(q.y);
		if (mode == 4) d = min(abs(q.x), abs(q.y));
		// rotate back so the image stays upright
		p = rotate(p, angle);
	} else if (mode == 5) {
		// radial fold
		float r   = length(p);
		float a   = atan2(p.y, p.x);
		float seg = 6.283185307 / float(segments);
		if (wedge == 1) {
			// plain rotated copies, no reflection inside the wedge
			d = r * sin(min(near_int(a / seg) * seg, 1.570796327));
			a = a - seg * floor(a / seg);   // [0, seg)
		} else {
			float h = seg * 0.5;
			d = r * sin(min(near_int(a / h) * h, 1.570796327));
			a = h * tri(a / h - 1.0, min(soft / max(h * r, 0.0001), 0.45));   // [0, seg/2]
		}
		p = float2(cos(a), sin(a)) * r;
	} else if (mode == 6) {
		// mirror tile: the whole frame, repeated and reflected tiles times
		float2 g = p / asp * tiles + 0.5;
		d = min(near_int(g.x) * aspect, near_int(g.y)) / tiles;
		float s = min(soft * tiles, 0.45);
		g = float2(tri(g.x, s / aspect), tri(g.y, s));
		p = (g - 0.5) * asp;
		centre = float2(0.5, 0.5);
	} else if (mode == 7) {
		// three-mirror kaleidoscope. Hexagons of six equilateral triangles
		// tile the plane: snap to the nearest hexagon centre, then fold its
		// six triangles onto one.
		float  L    = 1.0 / tiles;   // triangle side
		float2 cell = float2(3.0, 1.732050808) * L;
		float2 a0   = p - cell * floor(p / cell + 0.5);
		float2 q    = p - cell * 0.5;
		float2 a1   = q - cell * floor(q / cell + 0.5);
		p = a0;
		if (dot(a1, a1) < dot(a0, a0)) p = a1;

		float r = length(p);
		float a = atan2(p.y, p.x);
		float h = 1.047197551;   // 60 degrees
		d = r * sin(near_int(a / h) * h);
		a = h * tri(a / h, min(soft / max(h * r, 0.0001), 0.45));
		p = float2(cos(a), sin(a)) * r;
		d = min(d, L * 0.866025404 - dot(p, float2(0.866025404, 0.5)));
	} else {
		// tunnel: the radius folds back at every ring
		float r  = length(p);
		float rr = max(ring, 0.001);
		d = abs(r - rr * max(floor(r / rr + 0.5), 1.0));
		p = p * (rr * tri(r / rr, min(soft / rr, 0.45)) / max(r, 0.00001));
	}

	p = rotate(p, src_rot) / src_zoom;
	float2 uv = p / asp + centre + float2(src_x, src_y);

	// edge == 0: reflect back in, so the frame can never go blank
	// edge == 1: the Clamp sampler stretches edge pixels
	// edge == 2: explicit opt-in, blank outside the source frame
	if (edge == 0) uv = fold_uv(uv);
	float4 col = image.Sample(textureSampler, uv);
	if (edge == 2 && (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0))
		col = float4(0.0, 0.0, 0.0, 0.0);

	if (seam_w > 0.0) {
		float w = 1.0 - smoothstep(seam_w * 0.5, seam_w * 0.5 + px, d / k);
		w = w * seam_color.a;
		col = col + (float4(seam_color.rgb, 1.0) - col) * w;
	}

	return col;
}

technique Draw
{
	pass
	{
		vertex_shader = VSDefault(v_in);
		pixel_shader  = PSMirror(v_in);
	}
}
]]

-- Every shader uniform the filter sets. A missing one is a hard failure,
-- checked in info.create.
local PARAMS = {
	"mode", "pivot_x", "pivot_y", "angle", "aspect", "segments", "wedge",
	"tiles", "ring", "soft", "depth", "rec_scale", "rec_twist", "src_zoom",
	"src_rot", "src_x", "src_y", "edge", "seam_w", "px", "seam_color",
}

local MODE_KALEIDOSCOPE = 5
local MODE_TILE         = 6
local MODE_TRIANGLE     = 7
local MODE_TUNNEL       = 8

local info = {}
info.id           = "jazzi_mirror_filter"
info.type         = obs.OBS_SOURCE_TYPE_FILTER
info.output_flags = obs.OBS_SOURCE_VIDEO

info.get_name = function()
	return "Mirror"
end

-- Size of whatever this filter is sitting on top of.
--
-- obs_source_get_base_width returns 0 for async sources -- cameras, media
-- files, VLC -- which is what made the filter emit an empty frame when it was
-- applied straight to a capture device. Fall back to the canvas so the filter
-- always has something to draw into.
--
-- Don't fall back to obs_source_get_width(target): when the target is the
-- parent source, that asks the top of the filter chain -- this filter's own
-- get_width -- and recurses.
local function target_size(data)
	local target = obs.obs_filter_get_target(data.source)
	if target == nil then
		return 0, 0
	end

	local w = obs.obs_source_get_base_width(target)
	local h = obs.obs_source_get_base_height(target)

	if w == 0 or h == 0 then
		local ovi = obs.obs_video_info()
		if obs.obs_get_video_info(ovi) then
			w = ovi.base_width
			h = ovi.base_height
		end
	end

	return w, h
end

local function reset_motion(data)
	data.spin_phase     = 0.0
	data.src_spin_phase = 0.0
	data.drift_phase    = 0.0
end

info.create = function(settings, source)
	local data = {}
	data.source     = source
	data.width      = 1
	data.height     = 1
	data.ready      = false
	data.p          = {}
	data.seam_color = obs.vec4()
	reset_motion(data)

	obs.obs_enter_graphics()
	data.effect = obs.gs_effect_create(SHADER, "mirror_filter", nil)
	if data.effect ~= nil then
		for _, name in ipairs(PARAMS) do
			data.p[name] = obs.gs_effect_get_param_by_name(data.effect, name)
		end
	end
	obs.obs_leave_graphics()

	local missing = nil
	if data.effect ~= nil then
		for _, name in ipairs(PARAMS) do
			if data.p[name] == nil then
				missing = name
				break
			end
		end
	end

	if data.effect == nil then
		-- Keep returning a valid table: handing OBS a nil here makes every
		-- later callback index a nil value, which gives a dead filter instead
		-- of a clean pass-through.
		obs.script_log(obs.LOG_ERROR,
			"Mirror: shader failed to compile, passing the source through")
	elseif missing ~= nil then
		-- A missing handle would throw partway through video_render, between
		-- process_filter_begin and ..._end, leaving the render target
		-- untouched and emitting a transparent frame. Pass through instead.
		obs.script_log(obs.LOG_ERROR,
			"Mirror: shader parameter '" .. missing .. "' missing, passing the source through")
	else
		data.ready = true
	end

	info.update(data, settings)
	return data
end

info.destroy = function(data)
	if data ~= nil and data.effect ~= nil then
		obs.obs_enter_graphics()
		obs.gs_effect_destroy(data.effect)
		obs.obs_leave_graphics()
		data.effect = nil
		data.ready  = false
	end
end

info.get_defaults = function(settings)
	obs.obs_data_set_default_int(settings, "mode", 0)
	obs.obs_data_set_default_double(settings, "pivot_x", 50.0)
	obs.obs_data_set_default_double(settings, "pivot_y", 50.0)
	obs.obs_data_set_default_double(settings, "angle", 0.0)
	obs.obs_data_set_default_int(settings, "segments", 6)
	obs.obs_data_set_default_int(settings, "wedge", 0)
	obs.obs_data_set_default_int(settings, "tiles", 2)
	obs.obs_data_set_default_double(settings, "ring", 25.0)
	obs.obs_data_set_default_double(settings, "soft", 0.0)
	obs.obs_data_set_default_double(settings, "src_zoom", 100.0)
	obs.obs_data_set_default_double(settings, "src_rot", 0.0)
	obs.obs_data_set_default_double(settings, "src_x", 0.0)
	obs.obs_data_set_default_double(settings, "src_y", 0.0)
	obs.obs_data_set_default_int(settings, "depth", 1)
	obs.obs_data_set_default_double(settings, "rec_scale", 1.3)
	obs.obs_data_set_default_double(settings, "rec_twist", 0.0)
	obs.obs_data_set_default_double(settings, "spin", 0.0)
	obs.obs_data_set_default_double(settings, "src_spin", 0.0)
	obs.obs_data_set_default_double(settings, "drift_amount", 0.0)
	obs.obs_data_set_default_double(settings, "drift_rate", 0.1)
	obs.obs_data_set_default_int(settings, "seam_width", 0)
	obs.obs_data_set_default_int(settings, "seam_color", 0xFFFFFFFF)
	obs.obs_data_set_default_int(settings, "edge", 0)
end

-- Show only the controls the current settings actually use.
local function refresh_visibility(props, settings)
	local mode = obs.obs_data_get_int(settings, "mode")
	local function show(name, visible)
		obs.obs_property_set_visible(obs.obs_properties_get(props, name), visible)
	end

	show("segments", mode == MODE_KALEIDOSCOPE)
	show("wedge",    mode == MODE_KALEIDOSCOPE)
	show("tiles",    mode == MODE_TILE or mode == MODE_TRIANGLE)
	show("ring",     mode == MODE_TUNNEL)

	local recursive = obs.obs_data_get_int(settings, "depth") > 1
	show("rec_scale", recursive)
	show("rec_twist", recursive)

	show("drift_rate", obs.obs_data_get_double(settings, "drift_amount") > 0.0)
	show("seam_color", obs.obs_data_get_int(settings, "seam_width") > 0)
	return true
end

info.get_properties = function(data)
	local props = obs.obs_properties_create()

	local m = obs.obs_properties_add_list(props, "mode", "Mode",
		obs.OBS_COMBO_TYPE_LIST, obs.OBS_COMBO_FORMAT_INT)
	obs.obs_property_list_add_int(m, "Left to right (vertical seam)",  0)
	obs.obs_property_list_add_int(m, "Right to left (vertical seam)",  1)
	obs.obs_property_list_add_int(m, "Top to bottom (horizontal seam)", 2)
	obs.obs_property_list_add_int(m, "Bottom to top (horizontal seam)", 3)
	obs.obs_property_list_add_int(m, "Quad (both axes)",               4)
	obs.obs_property_list_add_int(m, "Kaleidoscope",                   MODE_KALEIDOSCOPE)
	obs.obs_property_list_add_int(m, "Mirror tile",                    MODE_TILE)
	obs.obs_property_list_add_int(m, "Triangle kaleidoscope",          MODE_TRIANGLE)
	obs.obs_property_list_add_int(m, "Tunnel (ring fold)",             MODE_TUNNEL)
	obs.obs_property_set_modified_callback(m, refresh_visibility)

	obs.obs_properties_add_float_slider(props, "pivot_x", "Mirror X (%)", 0.0, 100.0, 0.1)
	obs.obs_properties_add_float_slider(props, "pivot_y", "Mirror Y (%)", 0.0, 100.0, 0.1)
	obs.obs_properties_add_float_slider(props, "angle",   "Angle",     -180.0, 180.0, 0.1)
	obs.obs_properties_add_int_slider(props,   "segments","Segments",       2,    32, 1)

	local w = obs.obs_properties_add_list(props, "wedge", "Wedges",
		obs.OBS_COMBO_TYPE_LIST, obs.OBS_COMBO_FORMAT_INT)
	obs.obs_property_list_add_int(w, "Mirrored (snowflake)", 0)
	obs.obs_property_list_add_int(w, "Rotated (pinwheel)",   1)

	obs.obs_properties_add_int_slider(props,   "tiles", "Tiles",            1,    16, 1)
	obs.obs_properties_add_float_slider(props, "ring",  "Ring radius (%)", 5.0, 100.0, 0.1)
	obs.obs_properties_add_float_slider(props, "soft",  "Seam softness",   0.0, 100.0, 0.1)

	obs.obs_properties_add_float_slider(props, "src_zoom", "Source zoom (%)",     10.0, 800.0, 0.1)
	obs.obs_properties_add_float_slider(props, "src_rot",  "Source rotation",   -180.0, 180.0, 0.1)
	obs.obs_properties_add_float_slider(props, "src_x",    "Source offset X (%)", -50.0, 50.0, 0.1)
	obs.obs_properties_add_float_slider(props, "src_y",    "Source offset Y (%)", -50.0, 50.0, 0.1)

	local dp = obs.obs_properties_add_int_slider(props, "depth", "Recursion depth", 1, 8, 1)
	obs.obs_property_set_modified_callback(dp, refresh_visibility)
	obs.obs_properties_add_float_slider(props, "rec_scale", "Recursion scale",    0.5,   2.0, 0.01)
	obs.obs_properties_add_float_slider(props, "rec_twist", "Recursion twist", -180.0, 180.0, 0.1)

	obs.obs_properties_add_float_slider(props, "spin",     "Spin (°/s)",         -180.0, 180.0, 0.1)
	obs.obs_properties_add_float_slider(props, "src_spin", "Source spin (°/s)",  -180.0, 180.0, 0.1)
	local da = obs.obs_properties_add_float_slider(props, "drift_amount", "Pivot drift (%)", 0.0, 50.0, 0.1)
	obs.obs_property_set_modified_callback(da, refresh_visibility)
	obs.obs_properties_add_float_slider(props, "drift_rate", "Drift rate (Hz)", 0.01, 2.0, 0.01)
	obs.obs_properties_add_button(props, "reset_motion", "Reset motion", function()
		if data ~= nil then
			reset_motion(data)
		end
		return false
	end)

	local sw = obs.obs_properties_add_int_slider(props, "seam_width", "Seam line (px)", 0, 20, 1)
	obs.obs_property_set_modified_callback(sw, refresh_visibility)
	obs.obs_properties_add_color_alpha(props, "seam_color", "Seam line colour")

	local e = obs.obs_properties_add_list(props, "edge", "Outside frame",
		obs.OBS_COMBO_TYPE_LIST, obs.OBS_COMBO_FORMAT_INT)
	obs.obs_property_list_add_int(e, "Reflect (never goes blank)", 0)
	obs.obs_property_list_add_int(e, "Stretch edge pixels",        1)
	obs.obs_property_list_add_int(e, "Transparent",                2)

	-- The modified callbacks normally set this up, but don't rely on the
	-- properties view firing them before the panel is first drawn.
	if data ~= nil then
		local settings = obs.obs_source_get_settings(data.source)
		refresh_visibility(props, settings)
		obs.obs_data_release(settings)
	end

	return props
end

-- The Lua host always installs get_width/get_height for script sources, and
-- returns 0 when the script doesn't define them. That makes OBS treat the
-- filtered source as 0x0 -- scene items draw nothing, screenshots and
-- projectors fail -- so the output goes black. Report the target's size.
info.get_width = function(data)
	local w, _ = target_size(data)
	return w
end

info.get_height = function(data)
	local _, h = target_size(data)
	return h
end

info.update = function(data, settings)
	data.mode         = obs.obs_data_get_int(settings, "mode")
	data.pivot_x      = obs.obs_data_get_double(settings, "pivot_x") / 100.0
	data.pivot_y      = obs.obs_data_get_double(settings, "pivot_y") / 100.0
	data.angle        = obs.obs_data_get_double(settings, "angle")
	data.segments     = obs.obs_data_get_int(settings, "segments")
	data.wedge        = obs.obs_data_get_int(settings, "wedge")
	data.tiles        = obs.obs_data_get_int(settings, "tiles")
	data.ring         = obs.obs_data_get_double(settings, "ring") / 100.0
	data.soft         = obs.obs_data_get_double(settings, "soft") / 1000.0   -- 100% = 0.1 frame heights
	data.src_zoom     = obs.obs_data_get_double(settings, "src_zoom") / 100.0
	data.src_rot      = obs.obs_data_get_double(settings, "src_rot")
	data.src_x        = obs.obs_data_get_double(settings, "src_x") / 100.0
	data.src_y        = obs.obs_data_get_double(settings, "src_y") / 100.0
	data.depth        = obs.obs_data_get_int(settings, "depth")
	data.rec_scale    = obs.obs_data_get_double(settings, "rec_scale")
	data.rec_twist    = obs.obs_data_get_double(settings, "rec_twist")
	data.spin         = obs.obs_data_get_double(settings, "spin")
	data.src_spin     = obs.obs_data_get_double(settings, "src_spin")
	data.drift_amount = obs.obs_data_get_double(settings, "drift_amount") / 100.0
	data.drift_rate   = obs.obs_data_get_double(settings, "drift_rate")
	data.seam_width   = obs.obs_data_get_int(settings, "seam_width")
	data.edge         = obs.obs_data_get_int(settings, "edge")
	obs.vec4_from_rgba(data.seam_color, obs.obs_data_get_int(settings, "seam_color"))
end

-- Motion lives in data, not settings: animating writes nothing to the scene
-- collection, and the sliders stay where the user left them.
info.video_tick = function(data, seconds)
	data.spin_phase     = (data.spin_phase + data.spin * seconds) % 360.0
	data.src_spin_phase = (data.src_spin_phase + data.src_spin * seconds) % 360.0
	-- y runs at 1.5x the x rate for a Lissajous path; 4*pi keeps both
	-- sines continuous across the wrap
	data.drift_phase    = (data.drift_phase + data.drift_rate * seconds * 2.0 * math.pi)
		% (4.0 * math.pi)
end

info.video_render = function(data, effect)
	if not data.ready then
		obs.obs_source_skip_video_filter(data.source)
		return
	end

	local w, h = target_size(data)
	if w == 0 or h == 0 then
		obs.obs_source_skip_video_filter(data.source)
		return
	end
	data.width  = w
	data.height = h

	-- NO_DIRECT_RENDERING: the shader samples arbitrary coordinates, so the
	-- source has to be rendered to a texture first.
	if not obs.obs_source_process_filter_begin(data.source, obs.GS_RGBA,
			obs.OBS_NO_DIRECT_RENDERING) then
		return
	end

	local p = data.p
	local drift_x = data.drift_amount * math.sin(data.drift_phase)
	local drift_y = data.drift_amount * math.sin(data.drift_phase * 1.5)

	obs.gs_effect_set_int(p.mode, data.mode)
	obs.gs_effect_set_float(p.pivot_x, data.pivot_x + drift_x)
	obs.gs_effect_set_float(p.pivot_y, data.pivot_y + drift_y)
	obs.gs_effect_set_float(p.angle, data.angle + data.spin_phase)
	obs.gs_effect_set_float(p.aspect, w / h)
	obs.gs_effect_set_int(p.segments, data.segments)
	obs.gs_effect_set_int(p.wedge, data.wedge)
	obs.gs_effect_set_float(p.tiles, data.tiles)
	obs.gs_effect_set_float(p.ring, data.ring)
	obs.gs_effect_set_float(p.soft, data.soft)
	obs.gs_effect_set_int(p.depth, data.depth)
	obs.gs_effect_set_float(p.rec_scale, data.rec_scale)
	obs.gs_effect_set_float(p.rec_twist, data.rec_twist)
	obs.gs_effect_set_float(p.src_zoom, data.src_zoom)
	obs.gs_effect_set_float(p.src_rot, data.src_rot + data.src_spin_phase)
	obs.gs_effect_set_float(p.src_x, data.src_x)
	obs.gs_effect_set_float(p.src_y, data.src_y)
	obs.gs_effect_set_int(p.edge, data.edge)
	obs.gs_effect_set_float(p.seam_w, data.seam_width / h)
	obs.gs_effect_set_float(p.px, 1.0 / h)
	obs.gs_effect_set_vec4(p.seam_color, data.seam_color)

	obs.obs_source_process_filter_end(data.source, data.effect, w, h)
end

function script_description()
	return "<b>Mirror</b><br>Adds a Mirror filter to any source: " ..
	       "horizontal / vertical / quad folds with a draggable, rotatable " ..
	       "mirror line, radial and triangle kaleidoscopes, mirror tiles and " ..
	       "a tunnel fold, with built-in spin and drift."
end

function script_load(settings)
	obs.obs_register_source(info)
end
