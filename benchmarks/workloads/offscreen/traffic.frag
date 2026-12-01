#version 450

layout(set = 0, binding = 0) uniform usampler2D source;
layout(push_constant) uniform Config {
	uint fetches;
	uint texture_mask;
#ifdef XELP_SALT_DRAWS
	uint salt;
#endif
} config;
layout(location = 0) out uvec4 pixel;

void main()
{
	uvec2 xy = uvec2(gl_FragCoord.xy);
	uint value = xy.x * 747796405u + xy.y * 2891336453u + 1u;
	for (uint i = 0; i < config.fetches; i++) {
		ivec2 coord = ivec2((xy + i * uvec2(257, 313)) & config.texture_mask);
		uint texel = texelFetch(source, coord, 0).r;
		value = (value ^ texel) * 1664525u + 1013904223u;
	}
#ifdef XELP_SALT_DRAWS
	value ^= config.salt;
#endif
	pixel = value ^ uvec4(0, 0xa5a5a5a5u, 0x5a5a5a5au, 0xffffffffu);
}
