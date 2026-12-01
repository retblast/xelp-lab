#version 450

layout(push_constant) uniform Config {
	uint iterations;
#ifdef XELP_SALT_DRAWS
	layout(offset = 8) uint salt;
#endif
} config;
layout(location = 0) out uint pixel;

void main()
{
	uvec2 xy = uvec2(gl_FragCoord.xy);
	uint value = xy.x * 747796405u + xy.y * 2891336453u + 1u;
	for (uint i = 0; i < config.iterations; i++) {
		value ^= value << 13;
		value ^= value >> 17;
		value ^= value << 5;
	}
#ifdef XELP_SALT_DRAWS
	value ^= config.salt;
#endif
	pixel = value;
}
