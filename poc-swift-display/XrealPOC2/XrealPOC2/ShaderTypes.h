//
//  ShaderTypes.h
//  XrealPOC2
//
//  Header shared between Metal shaders and Swift (acts as the bridging header).
//  POC 2 uses simple 2D quads with no uniforms, so this is intentionally minimal.
//

#ifndef ShaderTypes_h
#define ShaderTypes_h

#import "xreal_imu.h"

// POC 4I probe 7 (TEMPORARY) — private CGVirtualDisplay interfaces for the
// mirror-path latency wear-test. Not Metal-safe, so guarded.
#ifndef __METAL_VERSION__
#import "CGVirtualDisplayPrivate.h"
#endif

#endif /* ShaderTypes_h */
