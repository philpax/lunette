# Included after glslang's project() call, so it applies to glslang's targets
# alone. glslang's generated parser takes most of LÖVR's build at -O2, and
# glslang only translates shaders when they are created, so the Debug
# configuration builds it at -O1.
string(REPLACE "-O2" "-O1" CMAKE_C_FLAGS_DEBUG "${CMAKE_C_FLAGS_DEBUG}")
string(REPLACE "-O2" "-O1" CMAKE_CXX_FLAGS_DEBUG "${CMAKE_CXX_FLAGS_DEBUG}")
