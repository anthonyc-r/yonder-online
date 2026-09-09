// Included before OGRE_UNIFORMS in each receiver.
#define LOCAL_LIGHT_CAPACITY 8
#define YONDER_LOCAL_LIGHT_UNIFORMS \
    uniform vec4 localLightPosition[LOCAL_LIGHT_CAPACITY]; \
    uniform vec4 localLightColour[LOCAL_LIGHT_CAPACITY]; \
    uniform float localLightCount; \
    uniform vec4 localLightReach0; \
    uniform vec4 localLightReach1; \
    uniform float mineAmbient;
