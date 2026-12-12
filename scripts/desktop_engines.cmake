# The FFI packages have no desktop CMake plugins. Build each locked Rust
# workspace in its own target directory and ship the libraries beside Flutter.
# Add dependencies in sequence so concurrent LTO links do not exhaust memory.
find_program(DOCHELPER_CARGO cargo)
if(NOT DOCHELPER_CARGO)
  message(FATAL_ERROR "Install Rust 1.92+ and put cargo on PATH to build DocHelper.")
endif()

set(previous_engine "")
foreach(kind IN ITEMS pdf text sheet word slide archive)
  set(rust "${CMAKE_CURRENT_LIST_DIR}/../packages/flutter_${kind}_core/rust")
  if(NOT EXISTS "${rust}/Cargo.lock")
    message(FATAL_ERROR "Missing ${kind} engine. Run git submodule update --init --recursive.")
  endif()
  set(engine "${kind}_ffi")
  set(output "${rust}/target/release")
  set(target_args "")
  if(WIN32)
    if(FLUTTER_TARGET_PLATFORM STREQUAL "windows-arm64")
      set(triple "aarch64-pc-windows-msvc")
    else()
      set(triple "x86_64-pc-windows-msvc")
    endif()
    set(target_args --target "${triple}")
    set(output "${rust}/target/${triple}/release")
  endif()
  set(lib "${output}/${CMAKE_SHARED_LIBRARY_PREFIX}${engine}${CMAKE_SHARED_LIBRARY_SUFFIX}")
  add_custom_target(dochelper_${kind}
    COMMAND "${DOCHELPER_CARGO}" build --release --locked --target-dir "${rust}/target"
            ${target_args} -p "${engine}"
    WORKING_DIRECTORY "${rust}"
    COMMENT "Building the DocHelper ${kind} engine"
    VERBATIM)
  if(previous_engine)
    add_dependencies(dochelper_${kind} ${previous_engine})
  endif()
  set(previous_engine dochelper_${kind})
  install(FILES "${lib}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)
endforeach()
add_dependencies(${BINARY_NAME} ${previous_engine})
