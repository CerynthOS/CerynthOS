cmake_minimum_required(VERSION 3.21)
project(cerynth_shell VERSION 0.1.0 LANGUAGES CXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
find_package(Qt6 6.6 REQUIRED COMPONENTS Quick QuickControls2 Network Concurrent DBus ShaderTools Svg)
find_package(Qt6 6.6 QUIET COMPONENTS WaylandCompositor)
qt_standard_project_setup(REQUIRES 6.6)

set(OBSERVER ${CMAKE_CURRENT_SOURCE_DIR}/../cerynth-observer)
qt_add_executable(cerynth-shell
    main.cpp native.cpp native.h
    ${OBSERVER}/monitor.cpp ${OBSERVER}/monitor.h
    ${OBSERVER}/approvals.cpp ${OBSERVER}/approvals.h
    ${OBSERVER}/controller.cpp ${OBSERVER}/controller.h
    ${OBSERVER}/projection.h ${OBSERVER}/transport.h)
target_include_directories(cerynth-shell PRIVATE ${OBSERVER})
target_link_libraries(cerynth-shell PRIVATE Qt6::Quick Qt6::QuickControls2 Qt6::Network Qt6::Concurrent Qt6::DBus Qt6::Svg pam)
target_compile_options(cerynth-shell PRIVATE -Wall -Wextra -Wpedantic -Werror)

file(GLOB SHELL_QML RELATIVE ${CMAKE_CURRENT_SOURCE_DIR} qml/*.qml qml/apps/*.qml)
list(REMOVE_ITEM SHELL_QML qml/Shell.qml)
file(GLOB SHELL_ICONS RELATIVE ${CMAKE_CURRENT_SOURCE_DIR} icons/*.svg)
file(GLOB SHELL_FONTS RELATIVE ${CMAKE_CURRENT_SOURCE_DIR} fonts/*.ttf)
foreach(file IN LISTS SHELL_QML)
    get_filename_component(name ${file} NAME)
    set_source_files_properties(${file} PROPERTIES QT_RESOURCE_ALIAS ${name})
endforeach()
set_source_files_properties(qml/Theme.qml PROPERTIES QT_QML_SINGLETON_TYPE TRUE)
qt_add_qml_module(cerynth-shell URI Cerynth.Shell VERSION 1.0 QML_FILES ${SHELL_QML})
qt_add_resources(cerynth-shell "assets" PREFIX "/" FILES ${SHELL_ICONS} ${SHELL_FONTS})
qt_add_shaders(cerynth-shell "shaders" PREFIX "/" FILES shaders/terrain.frag)

if(Qt6WaylandCompositor_FOUND)
    message(STATUS "Cerynth shell: building the Wayland compositor")
    set_source_files_properties(qml/Shell.qml PROPERTIES QT_RESOURCE_ALIAS Shell.qml)
    qt_target_qml_sources(cerynth-shell QML_FILES qml/Shell.qml)
    target_link_libraries(cerynth-shell PRIVATE Qt6::WaylandCompositor)
    target_compile_definitions(cerynth-shell PRIVATE CERYNTH_COMPOSITOR)
else()
    message(STATUS "Cerynth shell: Qt WaylandCompositor not found, preview mode only (install qt6-wayland)")
endif()

install(TARGETS cerynth-shell RUNTIME DESTINATION bin)
