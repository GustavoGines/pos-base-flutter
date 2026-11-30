cmake_minimum_required(VERSION 3.14)
project(updater LANGUAGES CXX)

add_executable(updater WIN32
  "main.cpp"
  "zip_reader.cpp"
  "Updater.rc"
  "../runner/runner.exe.manifest"
)

target_compile_features(updater PRIVATE cxx_std_17)
target_compile_options(updater PRIVATE /W4 /WX /wd"4100" /EHsc)
target_compile_definitions(updater PRIVATE
  "NOMINMAX"
  "WIN32_LEAN_AND_MEAN"
  "$<$<CONFIG:Debug>:_DEBUG>"
  "FLUTTER_VERSION=\"${FLUTTER_VERSION}\""
  "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}"
  "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}"
  "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}"
  "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}"
)

target_link_libraries(updater PRIVATE
  "shell32.lib"
  "ole32.lib"
  "uuid.lib"
)
