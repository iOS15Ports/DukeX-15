set(VCPKG_TARGET_ARCHITECTURE arm64)
set(VCPKG_CRT_LINKAGE dynamic)
set(VCPKG_LIBRARY_LINKAGE static)
set(VCPKG_CMAKE_SYSTEM_NAME iOS)
set(VCPKG_OSX_ARCHITECTURES arm64)
set(VCPKG_OSX_DEPLOYMENT_TARGET 15.2)
# glib's static libintl references CoreFoundation; its helper tools
# (gtester, gobject-query) fail to link without it on iOS.
set(VCPKG_LINKER_FLAGS "-framework CoreFoundation")
