# Changelog - POS Movil (Android)
Todos los cambios notables de la aplicacion movil de Android estan documentados aqui.


## [2.2.7] - 2026-11-30
### Paridad de Versión v2.2.7 con Ecosistema Caja4U
- Alineación de versión `v2.2.7` con Escritorio y Servidor Caja4U manteniendo estabilidad total en Android 14 / 15 / 16 e impresoras Bluetooth.

## [2.2.6] - 2026-11-30
### Paridad de Versión v2.2.6 con Ecosistema Caja4U
- Alineación de versión `v2.2.6` con Escritorio y Servidor Caja4U manteniendo estabilidad total en Android 14 / 15 / 16 e impresoras Bluetooth.

## [2.2.5] - 2026-11-30
### Paridad de Versión v2.2.5 con Ecosistema Caja4U
- Alineación de versión `v2.2.5` con Escritorio y Servidor Caja4U manteniendo estabilidad total en Android 14 / 15 / 16 e impresoras Bluetooth.

## [2.2.4] - 2026-11-30
### Paridad de Versión v2.2.4 con Ecosistema Caja4U
- Alineación de versión `v2.2.4` con Escritorio y Servidor Caja4U manteniendo interoperabilidad limpia con servidores en transición y estabilidad completa en Android 14 / 15 / 16.

## [2.2.3] - 2026-11-30
### Paridad de Versión v2.2.3 con Ecosistema Caja4U
- Alineación de versión `v2.2.3` con Escritorio y Servidor Caja4U manteniendo estabilidad total en Android 14 / 15 / 16 y Bluetooth.

## [2.2.2] - 2026-11-30
### Paridad de Versión v2.2.2 con Servidor Caja4U
- Alineación de versión `v2.2.2` con el ecosistema de Escritorio y Servidor Caja4U manteniendo estabilidad completa en Android 14 / 15 / 16 e impresoras Bluetooth.

## [2.2.1] - 2026-11-28
### Evolución Integral Caja4U Móvil v2.2.1
- **Clientes Ágiles y Facturación ARCA:** Alta y edición rápida de clientes sin DNI obligatorio con búsqueda instantánea por teléfono y compatibilidad plena con emisión fiscal Factura A, B y C.
- **Polirrubro Inteligente y Modo Exploración:** Aislamiento preciso de perfiles operativos según los rubros contratados en planes mixtos y sincronización transparente con el Modo Exploración de prueba.
- **Estabilidad Android 14 / 15 / 16 y Bluetooth:** Corrección definitiva del cierre inesperado al destruir o rotar `MainActivity` (`RECEIVER_NOT_EXPORTED` en `USBPrinterService` y guardas `isInitialized` sobre `bluetoothService`), manteniendo Bluetooth/Ubicación listos y compatibilidad 100% hacia atrás con servidores `v1.8.5`.
- **Modo Técnico y Estabilidad:** Alternancia limpia de canal en Configuración de Red (7 toques con reversión segura a canal Estable) y mejoras generales de rendimiento y conectividad.

## [2.1.1] - 2026-11-20
### Identidad Caja4U Móvil y Experiencia Visual
- Actualización completa a identidad corporativa **Caja4U Móvil • by Dev4U** con pantalla de inicio animada, íconos adaptativos y mejoras visuales en el catálogo y punto de venta móvil.
### Escáner Remoto, Lotes y Producción Propia
- Escáner remoto desde celular sincronizado también en flujos de Producción Propia, planilla matutina y buscadores de productos en PC.
- Soporte completo de lotes, fechas de vencimiento, validez en días y aislamiento modular por rubro (**Opción 1A** entre retail y ferretería).
### Estabilidad y Red
- Mejoras en menú de usuario compacto para pantallas móviles y mayor estabilidad de conectividad en la terminal móvil.

## [1.8.5] - 2026-09-06
### Agregado
- Formulario nivelado con todos los campos de la PC en la creación y edición de productos.
- Función de escanear productos y mandarlos directo al formulario de la PC para rellenado ultra rápido.

## [1.8.4] - 2026-09-03
### Gran Actualizacion (Mejoras desde v1.4.4)
- **Velocidad de Carga Optimizada en 4G:** El Panel de Ventas movil ahora carga la informacion en paralelo, reduciendo el tiempo de actualizacion de pantalla a mas de la mitad.
- **Ventas al instante:** Procesamiento altamente optimizado para redes moviles inestables. Las ventas remotas se concretan sin bloqueos.
- **Conexion Robusta:** Solucion a error de "Servidor Inaccesible" en conexiones 4G muy lentas (Timeout extendido).
- **Auto-Fallback Inteligente:** El sistema detecta y enruta los Websockets con subdominios personalizados de manera automatica.
- **Licencias y Seguridad:** Validacion de licencia optimizada que se reconecta de manera inmediata al minimizar y reabrir la app.
