# Historical Ogre qualification scenarios

These source fixtures document the previous renderer's graphical checks. They
are migration references, not build targets. Current automated coverage lives
in `GpuTest.cpp`, `ClientIntegrationTest.cpp`, `WorldStateTest.cpp`,
`VulkanAssetsTest.cpp` and the geometry/protocol/input tests above this folder.
The PostgreSQL recovery fixture has been ported in `GraphicalRecoveryTest.cpp`.

Atmospheric effects, HZB/HLOD, impostor transitions and exact historical visual
parity remain separate renderer milestones; these old checks have not been
represented as passing Vulkan tests.
