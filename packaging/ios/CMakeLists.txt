# Arara Music para iOS: projeto Xcode que liga a biblioteca Rust
# (crates/arara-ios, já compilada por build.sh) ao Qt para iOS.
# Use packaging/ios/build.sh em vez de chamar isto direto.
cmake_minimum_required(VERSION 3.22)
project(AraraMusic VERSION 0.7.55 LANGUAGES C CXX OBJC OBJCXX)

find_package(Qt6 6.8 REQUIRED COMPONENTS Core Gui Network Qml Quick QuickControls2 Multimedia Svg)

set(ARARA_RUST_LIB "" CACHE FILEPATH "libarara_ios.a feita pelo cargo")
set(ARARA_CXXQT_EXPORT "" CACHE PATH "CXX_QT_EXPORT_DIR usado no cargo build")
set(ARARA_APP_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../crates/arara-app")

# Inicializadores do cxx-qt (registram o módulo QML io.github.arara e os
# .qrc). Numa biblioteca estática o linker os jogaria fora, então entram
# como objetos soltos.
set(ARARA_INIT_OBJECTS
    "${ARARA_CXXQT_EXPORT}/crates/arara-ios/initializers.o"
    "${ARARA_CXXQT_EXPORT}/qml_modules/io/github/arara/plugin_init.o")
set_source_files_properties(${ARARA_INIT_OBJECTS} PROPERTIES EXTERNAL_OBJECT TRUE GENERATED TRUE)

set(ARARA_ASSETS "${CMAKE_CURRENT_SOURCE_DIR}/Assets.xcassets")

qt_add_executable(AraraMusic MACOSX_BUNDLE
    main.mm
    nowplaying.mm
    musiclibrary.mm
    ${ARARA_INIT_OBJECTS}
    ${ARARA_ASSETS})

set_source_files_properties(${ARARA_ASSETS} PROPERTIES MACOSX_PACKAGE_LOCATION Resources)

target_link_libraries(AraraMusic PRIVATE
    "${ARARA_RUST_LIB}"
    Qt6::Core Qt6::Gui Qt6::Network Qt6::Qml Qt6::Quick Qt6::QuickControls2
    Qt6::Multimedia Qt6::Svg
    "-framework AVFoundation" "-framework MediaPlayer" "-framework UIKit"
    "-framework Foundation" "-framework CoreFoundation" "-framework Security"
    "-framework SystemConfiguration" "-liconv" "-lresolv" "-lc++")

set_target_properties(AraraMusic PROPERTIES
    OUTPUT_NAME "AraraMusic"
    MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/Info.plist"
    MACOSX_BUNDLE_GUI_IDENTIFIER "io.github.githyot.AraraMusic"
    MACOSX_BUNDLE_BUNDLE_VERSION "${PROJECT_VERSION}"
    MACOSX_BUNDLE_SHORT_VERSION_STRING "${PROJECT_VERSION}"
    XCODE_ATTRIBUTE_PRODUCT_BUNDLE_IDENTIFIER "io.github.githyot.AraraMusic"
    XCODE_ATTRIBUTE_TARGETED_DEVICE_FAMILY "1,2"
    XCODE_ATTRIBUTE_IPHONEOS_DEPLOYMENT_TARGET "16.0"
    XCODE_ATTRIBUTE_ASSETCATALOG_COMPILER_APPICON_NAME "AppIcon"
    XCODE_ATTRIBUTE_ENABLE_BITCODE "NO"
    XCODE_ATTRIBUTE_CODE_SIGNING_ALLOWED "NO"
    XCODE_ATTRIBUTE_CODE_SIGNING_REQUIRED "NO"
    XCODE_ATTRIBUTE_CODE_SIGN_IDENTITY ""
    # O QML do app está dentro da biblioteca (qrc); o qmlimportscanner lê os
    # arquivos daqui para saber quais plugins QML do Qt ligar (QtQuick,
    # Controls, Layouts, Dialogs, QtMultimedia, Qt.labs.settings...).
    QT_QML_ROOT_PATH "${ARARA_APP_DIR}/qml")

# Áudio pelo AVFoundation do próprio iOS; o plugin FFmpeg do Qt precisaria
# das bibliotecas do FFmpeg, que não vêm com o Qt para iOS.
qt_import_plugins(AraraMusic
    INCLUDE Qt6::QDarwinMediaPlugin
    EXCLUDE Qt6::QFFmpegMediaPlugin)
# Plugins QML do Qt (QtQuick, Controls, Layouts, Dialogs, QtMultimedia,
# Qt.labs.settings...). O Qt para iOS é estático: o qmlimportscanner só lê os
# .qml da pasta deste CMakeLists (packaging/ios), não os do app, que estão
# dentro da biblioteca Rust. Sem isso nenhum plugin entrava e o app abria com
# a tela preta ("module QtQuick plugin qtquick2plugin not found"). Então
# juntamos aqui todos os "import" do QML do app num arquivo que o scanner lê.
file(GLOB_RECURSE ARARA_QML_FILES "${ARARA_APP_DIR}/qml/*.qml")
set(ARARA_QML_IMPORTS "")
foreach(qml IN LISTS ARARA_QML_FILES)
    file(STRINGS "${qml}" lines REGEX "^[ \t]*import[ \t]+[A-Za-z]")
    foreach(line IN LISTS lines)
        string(REGEX REPLACE "//.*$" "" line "${line}")
        string(STRIP "${line}" line)
        list(APPEND ARARA_QML_IMPORTS "${line}")
    endforeach()
endforeach()
list(REMOVE_DUPLICATES ARARA_QML_IMPORTS)
list(SORT ARARA_QML_IMPORTS)
list(JOIN ARARA_QML_IMPORTS "\n" ARARA_QML_IMPORTS_TEXT)
list(LENGTH ARARA_QML_IMPORTS n_imports)
message(STATUS "Arara: ${n_imports} imports QML para o qmlimportscanner")
file(WRITE "${CMAKE_CURRENT_SOURCE_DIR}/qml-imports/Imports.qml"
    "// Gerado pelo CMakeLists.txt: só para o qmlimportscanner (não vai para o app).\n${ARARA_QML_IMPORTS_TEXT}\nQtObject {}\n")
qt_import_qml_plugins(AraraMusic)
qt_finalize_executable(AraraMusic)
