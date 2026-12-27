set(root "${CMAKE_CURRENT_LIST_DIR}/../../..")
set(fonts "${root}/assets/fonts/embedded")
idf_component_register(
  SRCS main.cpp net.cpp store.cpp update.cpp
       "${root}/shared/core/core.cpp" "${root}/shared/core/pairing.cpp" "${root}/shared/ui/ui.cpp"
  INCLUDE_DIRS "." "${root}/shared/core" "${root}/shared/ui"
  PRIV_INCLUDE_DIRS "${root}/third_party/json"
  EMBED_FILES "${fonts}/text.ttf" "${fonts}/label.ttf" "${fonts}/title.ttf" "${fonts}/mono.ttf" "${fonts}/icons.ttf"
  REQUIRES board panel_driver esp_lcd esp_timer esp_event esp_netif esp_wifi esp_eth esp-tls tcp_transport nvs_flash app_update
           mbedtls esp_driver_uart esp_driver_usb_serial_jtag esp_app_format bootloader_support)
target_compile_options(${COMPONENT_LIB} PRIVATE -Wno-missing-field-initializers)
