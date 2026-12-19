The bundled [MediaRemoteAdapter v0.9.1](https://github.com/ungive/mediaremote-adapter/tree/ca788dc4375c50433e64c7891a8002eda2018a3d) is distributed under the BSD 3-Clause license in [THIRD_PARTY_LICENSES](../THIRD_PARTY_LICENSES).

Build from the linked source with Xcode and CMake on macOS.

```sh
cmake -B out -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DCMAKE_INSTALL_NAME_DIR=@rpath -DCMAKE_BUILD_WITH_INSTALL_NAME_DIR=ON
cmake --build out
codesign --force --sign - out/MediaRemoteAdapterTestClient
```

Copy the framework and test client from `out/` and the script from `bin/` into this directory together. The framework is ad hoc signed by CMake. Both binaries support arm64 and x86_64.
