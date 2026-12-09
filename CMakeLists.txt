cmake_minimum_required(VERSION 3.21)
project(NetEmul VERSION 0.9.6 LANGUAGES CXX)

find_package(Qt5 5.15 REQUIRED COMPONENTS Widgets PrintSupport Script Xml)
set(CMAKE_CXX_STANDARD 14)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
set(CMAKE_AUTOUIC ON)
set(CMAKE_AUTORCC ON)
set(CMAKE_AUTOUIC_SEARCH_PATHS "${CMAKE_CURRENT_SOURCE_DIR}/src/forms")

file(GLOB_RECURSE netemul_sources CONFIGURE_DEPENDS
    "src/*.cpp" "src/*.h" "basicnetlib/*.cpp" "basicnetlib/*.h")
add_executable(NetEmul MACOSX_BUNDLE ${netemul_sources} netemul.qrc)
target_include_directories(NetEmul PRIVATE
    src src/chips src/commands src/controls src/delegats src/devices
    src/dialogs src/factories src/graphics src/interfaces src/models
    src/other src/programs src/states src/tools basicnetlib basicnetlib/packets)
target_compile_definitions(NetEmul PRIVATE
    BASICNETLIB_LIBRARY DOC_PATH="doc" SCRIPT_PATH="scripts" TRANSLATIONS_PATH="translation")
target_link_libraries(NetEmul PRIVATE Qt5::Widgets Qt5::PrintSupport Qt5::Script Qt5::Xml)
if(APPLE)
    set_target_properties(NetEmul PROPERTIES
        MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/packaging/Info.plist.in")
endif()
