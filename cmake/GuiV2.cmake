if("${CMAKE_SYSTEM_NAME}" STREQUAL "Emscripten")
    qt_add_executable(${PROJECT_NAME}
        ${SOURCES}
    )

    # Axiom OOM, Help Scout #24199.
    #
    # We set neither of these before, so Qt6WasmMacros.cmake supplied its
    # fallbacks: INITIAL_MEMORY 50MB and MAXIMUM_MEMORY 4GB. Startup then grows
    # the heap 50 -> 60 -> 72 -> 86.4MB, and a wasm heap is one contiguous
    # range, so every grow is a fresh allocation and a copy.
    #
    # Measured on an Axiom (Chrome 106 WebView, rk3288, 32-bit):
    #
    #   single allocation, clean page     299.9 MB
    #   reachable by growing from 50MB    258.3 MB
    #   still free after compile          160 MB ok, 192 MB fails
    #
    # Three things follow. Growth reaches 41.6MB less than one upfront request,
    # so claiming the heap early is the right direction. The ceiling that
    # matters is the one after compile, not on a clean page: instantiate
    # competes with the module's own cost, and download plus compile spend
    # 108-140MB of the budget for a 39.79MB module. And an earlier 256MB attempt
    # failed at instantiate for exactly that reason -- 299.9 - 256 leaves less
    # than the module's raw bytes.
    #
    # 128MB sits 41.6MB above the measured bench peak and 32MB below the
    # measured wall, leaving room for a device under more load than the bench
    # one. Growth still works above it if a larger system needs more.
    #
    # Note the declared maximum is not implicated: 4GB and maximum = initial
    # both allocated 299.9MB, so lowering QT_WASM_MAXIMUM_MEMORY is not a fix.
    #
    # A/B with -DVENUS_WASM_INITIAL_MEMORY=50MB for the old behaviour.
    set(VENUS_WASM_INITIAL_MEMORY "128MB" CACHE STRING
        "Emscripten INITIAL_MEMORY for the wasm build (Qt's own default is 50MB)")
    set_target_properties(${PROJECT_NAME} PROPERTIES
        QT_WASM_INITIAL_MEMORY "${VENUS_WASM_INITIAL_MEMORY}")
    message(STATUS "wasm INITIAL_MEMORY: ${VENUS_WASM_INITIAL_MEMORY}")

    # MinSizeRel strips the name section, which is why the crash reports off the
    # Axioms carry frames like "wasm-function[45421]" with nothing to map them
    # to. --profiling-funcs keeps the names so a stack is readable. Indices are
    # per-build, so this cannot decode logs captured from an earlier binary; it
    # only helps for reproductions on this one.
    option(VENUS_WASM_PROFILING_FUNCS
        "Keep wasm function names so crash stacks symbolize" ON)
    if(VENUS_WASM_PROFILING_FUNCS)
        target_link_options(${PROJECT_NAME} PRIVATE "--profiling-funcs")
        message(STATUS "wasm function names: kept (--profiling-funcs)")
    endif()

    set_target_properties(${PROJECT_NAME} PROPERTIES LINK_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/wasm/index.html")
    add_custom_target(WasmFiles SOURCES wasm/index.html)
    add_custom_command(
       TARGET ${PROJECT_NAME} POST_BUILD
       COMMAND ${CMAKE_COMMAND} -E copy
            "${CMAKE_CURRENT_SOURCE_DIR}/wasm/index.html"
            "${CMAKE_CURRENT_BINARY_DIR}/venus-gui-v2.html"
       COMMAND ${CMAKE_COMMAND} -E copy
            "${CMAKE_CURRENT_SOURCE_DIR}/images/victronenergy.svg"
            "${CMAKE_CURRENT_BINARY_DIR}/victronenergy.svg"
       COMMAND ${CMAKE_COMMAND} -E copy
            "${CMAKE_CURRENT_SOURCE_DIR}/images/victronenergy-light.svg"
            "${CMAKE_CURRENT_BINARY_DIR}/victronenergy-light.svg"
       COMMAND ${CMAKE_COMMAND} -E copy
            "${CMAKE_CURRENT_SOURCE_DIR}/images/device-frame.svg"
            "${CMAKE_CURRENT_BINARY_DIR}/device-frame.svg"
    )
elseif("${CMAKE_SYSTEM_NAME}" STREQUAL "Darwin")
    list(APPEND venusCompileFlags  ${UNIX_COMPILE_FLAGS})
    qt_add_executable(${PROJECT_NAME}
      MACOSX_BUNDLE
      ${SOURCES}
    )
elseif("${CMAKE_SYSTEM_NAME}" STREQUAL "Windows")
    qt_add_executable(${PROJECT_NAME}
        ${SOURCES}
    )
elseif(VENUS_DESKTOP_BUILD)
    qt_add_executable(${PROJECT_NAME}
        ${SOURCES}
    )
else()
    list(APPEND venusCompileFlags ${UNIX_COMPILE_FLAGS})
    qt_add_executable(${PROJECT_NAME}
        ${SOURCES}
    )
endif()

qt_add_qml_module(${PROJECT_NAME}
    URI ${PROJECT_NAME}
    VERSION 1.0
    RESOURCE_PREFIX /
    QML_FILES ${GUIV2_QML_SOURCES}
    IMPORTS Victron.VenusOS
)

qt_add_resources(${PROJECT_NAME} "${PROJECT_NAME}_translations_resources"
    PREFIX "/i18n"
    BIG_RESOURCES
    FILES ${BUILD_DIR_QM_FILES}
)

install(TARGETS ${PROJECT_NAME}
    DESTINATION ${CMAKE_INSTALL_BINDIR}
    BUNDLE DESTINATION .
    LIBRARY DESTINATION ${CMAKE_INSTALL_LIBDIR}
)

if (${VENUS_GX_BUILD})
    qt_query_qml_module(${PROJECT_NAME} QML_FILES module_qml_files QMLDIR module_qmldir)
    install(FILES ${module_qml_files} ${module_qmldir} $<TARGET_FILE:${PROJECT_NAME}> DESTINATION ${CMAKE_INSTALL_BINDIR})
    install(FILES $<TARGET_FILE:${PROJECT_NAME}> DESTINATION ${CMAKE_INSTALL_BINDIR} PERMISSIONS OWNER_EXECUTE OWNER_WRITE OWNER_READ)
endif()

if (WIN32 OR APPLE)
    if (WIN32)
        set(VENUS_DEPLOY_TOOL_OPTIONS --qmldir "${PROJECT_SOURCE_DIR}")
    else()
        set(VENUS_DEPLOY_TOOL_OPTIONS "-qmldir=${PROJECT_SOURCE_DIR}")
    endif()

    qt_generate_deploy_app_script(
        TARGET ${PROJECT_NAME}
        OUTPUT_SCRIPT deploy_script
        NO_TRANSLATIONS
        NO_COMPILER_RUNTIME
        DEPLOY_TOOL_OPTIONS ${VENUS_DEPLOY_TOOL_OPTIONS}
    )
    install(SCRIPT ${deploy_script})
endif()

target_compile_definitions(${PROJECT_NAME}
    PRIVATE $<$<OR:$<CONFIG:Debug>,$<CONFIG:RelWithDebInfo>>:QT_QML_DEBUG>)

add_link_options(
    $<$<CONFIG:RELEASE>:-s>     # strip the binary for Release builds
    $<$<CONFIG:MINSIZEREL>:-s>  # strip the binary for MinSizeRel builds
)

target_link_libraries(${PROJECT_NAME} PRIVATE
    Qt6::Core
    Qt6::Gui
    Qt6::Qml
    Qt6::Quick
    Qt6::Svg
    Qt6::Xml
    Qt6::Mqtt
)

if(VENUS_WEBASSEMBLY_BUILD)
    target_link_libraries(${PROJECT_NAME} PRIVATE
        Qt6::WebSockets
    )
else()
    target_link_libraries(${PROJECT_NAME} PRIVATE
        Qt6::DBus
    )
endif()
