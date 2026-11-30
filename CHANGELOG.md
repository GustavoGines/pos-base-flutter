# Changelog - Caja4U (Frontend)
Todos los cambios notables de la aplicación de caja (Flutter/Windows/Android) están documentados aquí.


## [2.2.7] - 2026-11-30
### Arquitectura OTA Nativa Definitiva (`v1.8.5 -> v2.2.7+` sin Scripts `.ps1` ni AOT `dart compile exe`)
- **Fase 2 Integrada en `Sistema_POS.exe` (`BackendOtaInstallerService`):** La actualización del Servidor Local corre ahora 100% dentro de la aplicación mediante un `Isolate` secundario y llamadas Win32 FFI (`CreateProcessW` con `CREATE_NO_WINDOW`), eliminando por completo `updater.exe` y `_ota_launcher_*.ps1` en Fase 2, aprovechando el token elevado heredado sin UAC extra, purgando `bootstrap/cache/*.php` antes de `artisan`, reportando avance continuo y mostrando la confirmación final en pantalla con botón **Continuar**.
- **Nuevo `updater.exe` Nativo C++17 MSVC (`SUBSYSTEM:WINDOWS`) y Fin de Scripts en `%TEMP%`:** Reemplazo definitivo del compilado `dart compile exe` por un ejecutable GUI C++17 nativo integrado en CMake con recursos corporativos `Dev4U / Caja4U`, invocación directa por `ShellExecuteExW("runas")`, actualización de accesos directos vía COM `IShellLinkW` (eliminando `caja4u_brand_migrate.ps1`) y corrección del etiquetado de versión (`SERVIDOR v1.8.5` / `versión anterior`, jamás `vanterior`).

## [2.2.6] - 2026-11-30
### Cierre Limpio de Fase 2 OTA (`v1.8.5 -> v2.2.6`), Consola Oculta en Backend y Progreso Continuo
- **Purga Previa de `bootstrap/cache` en `updater.exe`:** Eliminación en `dart:io` puro de manifiestos cacheados previos (`packages.php`, `services.php`, `config.php`, `routes*.php`) antes de invocar `php artisan`, evitando bloqueos por paquetes de desarrollo heredados (`Laravel\Pail`) al migrar desde `v1.8.5`.
- **Ejecución Oculta del Servidor y Confirmación en Pantalla:** El actualizador del Servidor Local corre en segundo plano (`-WindowStyle Hidden`) sin ventana negra sobre la app, reporta avance continuo cada `500` entradas verificadas y al finalizar actualiza la vista a `AL DÍA` mostrando la confirmación de instalación exitosa con botón directo `Continuar al Sistema`.

## [2.2.5] - 2026-11-30
### Reputación Limpia de `updater.exe` ante Windows Defender y Diagnóstico Win32 Exacto en Fase 2
- **Ejecutable `updater.exe` 100% `dart:io` Puro (Cero Falsos Positivos AV):** Eliminación de invocaciones externas innecesarias (`Unblock-File` con `-ExecutionPolicy Bypass`, `taskkill` y `explorer.exe`) dentro de `updater.exe`, restaurando el relanzamiento nativo limpio de `v2.2.3` y la limpieza de respaldos `.bak-*` en Dart puro verificada con `MpCmdRun.exe` (`0 threats found`).
- **Diagnóstico Real de Errores de Lanzamiento (`ERROR_CANCELLED 1223` vs `LAUNCH_ERROR`):** El launcher elevado y `UpdateDialog` inspeccionan ahora `NativeErrorCode` y `Test-Path`, reportando cancelación de UAC únicamente cuando el código Win32 es `1223` y exponiendo el detalle exacto ante cualquier otro bloqueo del sistema.

## [2.2.4] - 2026-11-30
### Blindaje Integral del Puente OTA (`v1.8.5 -> v2.2.4`) en AppData, Licencias Legadas y Updater
- **Reconciliación de Canal y Preferencias (`com.example -> Dev4U\Caja4U`):** Sincronización determinista de `update_channel`, `pos_api` y `backend_install_path` desde instalaciones `v1.8.5` incluso si existía configuración previa en `Dev4U\Caja4U`, más fallback automático `stable -> beta` en Fase 2 cuando el paquete coincide con el Frontend recién instalado.
- **Interoperabilidad de Licencia contra Servidores `v1.8.5`:** Derivación local bajo demanda de `X-Ota-Token` (`SHA-256`) a partir de `license_key` cruda cuando el servidor local aún no emite `license_ota_token` y supresión de sincronizaciones redundantes `POST /api/settings/license/sync` hasta finalizar la migración del Backend.
- **Instancia Única Win32 y Relanzamiento Limpio en `updater.exe`:** Guard de instancia única con foco automático de ventana en Windows, cierre garantizado tras 5s (`taskkill /F /IM Sistema_POS.exe`), limpieza recursiva de archivos residuales `.bak-*` y relanzamiento en contexto de usuario estándar vía `explorer.exe`.

## [2.2.3] - 2026-11-30
### Continuación Automática Manos Libres en Actualización Integral (`v1.8.5 -> v2.2.3`)
- **Disparo Automático de Fase 2 sin Clic Manual:** Al reabrir la aplicación tras actualizar el Frontend, la PC Servidor Principal inicia de inmediato y sin intervención manual la descarga, migración de Base de Datos y actualización de tareas del Servidor Local con auto-cierre al finalizar, guardia anti-bucle ante cortes de red o cancelación de UAC, reintentos automáticos frente a hipos `HTTP 500` de `v1.8.5` y aviso pasivo limpio en Cajas Secundarias LAN.

## [2.2.2] - 2026-11-30
### Blindaje Anti-Split-Brain en Actualización Integral de Servidor Local
- **Sincronización Garantizada App + Servidor (`v1.8.5 -> v2.2.2`):** Guardia activa Anti-Split-Brain en la PC Servidor Principal que impide operar con Base de Datos desfasada tras actualizar el Frontend, conserva el estado pendiente ante cortes de red o cancelación de UAC, dispara automáticamente la Fase 2 de migraciones y tareas en segundo plano, y prioriza la versión exacta de PHP configurada en `laragon.ini` dentro de `updater.exe`.

## [2.2.1] - 2026-11-26
### Bienvenido a Caja4U v2.2.1 — Evolución Integral desde v1.8.5
- **Nueva Identidad Caja4U • by Dev4U y Mostrador Ágil:** Renovación visual completa de escritorio e íconos, alta rápida de clientes sin DNI obligatorio con búsqueda por teléfono, menú contextual en catálogo, edición veloz de precios e importación Excel mediante arrastrar y soltar.
- **Facturación Electrónica ARCA / AFIP y Contabilidad IVA:** Emisión directa de Facturas y Notas de Crédito A, B y C con código QR oficial en tickets térmicos 58mm/80mm y A4, asistente paso a paso para certificados digitales, percepciones IIBB, Libro IVA Ventas/Compras y posición mensual.
- **Finanzas, Proveedores y Balance Mensual Exacto:** Gestión integral de Proveedores, Facturas de Compra, Cheques de Terceros, Gastos Operativos y nuevo Balance Mensual con cálculo desglosado de Egresos Totales (`Mercadería + Gastos`) y Resultado Neto según plan activo.
- **Desglose de Costo + Flete en Compras, Catálogo y Mostrador:** Nuevo panel de Costo de Lista + Flete en Catálogo, Grilla Rápida (`+% Flete`), Importación Excel y `Ctrl+E` / `Cobrar` (absorbiendo en margen o sumando al cobro al centavo), más prorrateo de Flete en Factura y Transporte/Expreso Aparte en Compras con asiento atómico opcional en Caja, trazabilidad en Análisis de Gastos y cero doble cómputo en Balance Mensual.
- **Lotes, Vencimientos, Producción Propia y Polirrubros:** Control de vencimientos FEFO/FIFO con alertas predictivas en campanita, Planilla Matutina de Producción Propia y perfiles operativos adaptados a 6 rubros comerciales con aislamiento inteligente en planes mixtos.
- **Mercado Pago QR / Point, E-Commerce y Demos Híbridas Offline:** Cobros instantáneos con QR dinámico y Posnet Point, sincronización con Mercado Libre, Tiendanube y WooCommerce, Modo Exploración Híbrido multi-rubro con fotos de estudio `.webp` offline y vista previa completa de Libro IVA / Posición Mensual sin riesgo fiscal ante ARCA, más actualizador OTA diferencial ultrarrápido con protección Server-First en Cajas Secundarias LAN.
- **Papelera de Reciclaje Empresarial y Acciones en Lote:** Nueva interfaz responsiva con las 14 categorías del sistema y contadores en vivo, buscador instantáneo, filtros por antigüedad, paginación completa, selección múltiple (`Seleccionar página` y `Seleccionar categoría`), restauración o destrucción masiva protegida por PIN de Administrador con resumen detallado de elementos omitidos, insignia visual `"Protegido por historial"` y sincronización automática de catálogos y reportes al restaurar.
- **Calculadora Ferretera de Mostrador (F7) Evolucionada:** Cálculo geométrico de Pieza Completa (`4 paredes` por perímetro + cielorraso opcional y descuento seguro de puertas/ventanas), Techos a `2 Aguas` con cumbrera sugerida, blindaje automático contra descalces entre medida simulada y precio/SKU real, y nuevo Asesor Inteligente de Catálogo con optimización a mejor envase y carga en 1 clic de combos exactos (`1×4L + 1×1L`).

## [2.2.0] - 2026-11-25
### Clientes Ágiles sin DNI Obligatorio y Búsqueda Inteligente
- Alta y edición rápida de clientes Consumidor Final y Cuentas Corrientes con DNI / Documento 100% opcional y búsqueda instantánea por número de teléfono.
- Coherencia fiscal automática ante ARCA: emisión directa de Factura B/C para clientes sin documento por debajo del tope vigente y validación estricta de CUIT para Factura A, Exentos y Percepción IIBB.
### Modo Exploración con Datos de Ejemplo por Rubro
- Carga guiada en un clic de catálogos, clientes, proveedores y turnos de muestra adaptados a 6 rubros (Minimercado, Ferretería, Indumentaria, Panadería, Carnicería y Gastronomía).
- Protección fiscal automática que bloquea emisiones accidentales en ARCA mientras haya datos de ejemplo activos y limpieza integral segura para iniciar el negocio real desde cero.
### Centro de Licencias, Pruebas Gratuitas y Actualizaciones OTA v2
- Avisos claros de vencimiento a fin del día (`23:59:59`), verificación en un clic desde la pantalla de estado y protección inteligente frente a desajustes de reloj de Windows.
- Nuevo canal informativo de novedades por versión para licencias de Pago Único y actualizaciones continuas autenticadas para suscripciones activas.
### Blindaje de Servicios en Segundo Plano y Copias de Seguridad
- Suspensión y reactivación garantizada de WebSockets Reverb, Colas y Tareas Programadas durante actualizaciones de servidor y preservación estricta del estado de licencia al restaurar respaldos.

## [2.1.2] - 2026-11-21
### Blindaje de Red Multi-Caja, Preservación de IP del Cliente y Reinicio de Servicios OTA
- Preservación estricta de la IP LAN configurada por el cliente (`pos_api` / `pos_api_local`) durante actualizaciones OTA y migración de preferencias, evitando sobreescrituras con valores por defecto.
- Detección automática de terminales secundarias en red LAN (`NetworkInterface`) para evitar que una caja secundaria intente actualizar un servidor local durante el encadenamiento OTA.
- Reinicio automático en caliente de servicios en segundo plano (`Reverb`, `Queue Worker` y `Scheduler`) y actualización de íconos en accesos directos de Escritorio (`Caja4U` y `Servidor Caja4U`).

## [2.1.1] - 2026-11-21
### Actualizador OTA Diferencial Ultrarrápido y Blindaje Anti-Antivirus
- Extracción diferencial inteligente por tamaño y `CRC-32` desde el directorio central del ZIP sin descomprimir ni escribir archivos sin cambios, reduciendo el tiempo de actualización de minutos a segundos.
- Descarga automática de paquete liviano de servidor (~850 KB) cuando `composer.lock` no cambia, manteniendo compatibilidad total con clientes `v1.8.5` y `v2.1.0`.
- Commit atómico de versión post-migración, protección de terminales secundarias en red LAN y lanzamiento nativo compatible con Windows 10/11 y antivirus (Avast / Defender).

## [2.1.0] - 2026-11-20
### Identidad Visual y Rebranding (Caja4U • by Dev4U)
- Nueva identidad corporativa **Caja4U • by Dev4U** en barra superior, pantalla de acceso, ventana de Windows, Android y actualizador OTA.
- Nuevos íconos de alta resolución (`app_icon.ico`, `app_logo.png` y Adaptive Icons de Android).
- Migración transparente y automática en OTA de preferencias locales (`SharedPreferences`) y accesos directos de Escritorio (`Sistema POS` -> `Caja4U`) sin pérdida de configuración en terminales en producción.
### Lotes, Vencimientos, Producción Propia y Aislamiento Modular (Opción 1A)
- Control de vencimientos por lotes en catálogo, compras, stock y campanita de alertas predictivas con validez en días sincronizada con fecha de vencimiento.
- Módulo de Producción Propia, recetas multi-nivel y Planilla Rápida Matutina para horneado/elaboración diaria.
- Aislamiento modular `batch_expiration` y `production` según rubro (`retail` vs `hardware_store`) y addons de licencia.
### Facturación Electrónica ARCA / AFIP, Libro IVA y Comprobantes
- Emisión de Factura A con validación estricta de receptor (CUIT de 11 dígitos y Condición frente al IVA) y percepciones IIBB.
- Vistas de Libro IVA Compras y Ventas, posición mensual de IVA y rediseño de comprobantes A4/Carta y térmicos 58mm/80mm con código QR oficial de ARCA/AFIP.
- Asistente paso a paso para generación de CSR y vinculación de certificados digitales ARCA/AFIP con Modo Entorno Demo (Homologación).
### Mejoras de Usabilidad, Catálogo y Proveedores
- Menú contextual con clic derecho en la tabla de catálogo (acciones individuales y masivas), cambio rápido de precio y duplicación de productos.
- Carga compacta de ítems en facturas/remitos de proveedores con soporte multi-lote y creación rápida de productos preseleccionando el proveedor actual.
- Rediseño del menú principal, unificación de carga de logo del negocio y limpieza de textos corruptos (mojibake UTF-8) en todo el sistema.

## [2.0.1] - 2026-10-12
### Correcciones
- Corrección de codificación UTF-8 en pantalla de configuraciones (eliminación de caracteres mojibake en títulos, listas de precios, asignación de terminal y planes).
- Actualización de compatibilidad de Java 21 para Gradle 9 y Android SDK 36 en pipeline móvil.

## [2.0.0] - 2026-10-12
### E-commerce y Plataformas Web
- Módulo de integraciones omnicanal para Mercado Libre, WooCommerce, Tiendanube y plataforma web propia.
- Acciones directas de importación y exportación de catálogo y sincronización en tiempo real.
- Bloqueo y protección de funciones de sincronización según plan contratado con diálogo interactivo de actualización.
### Importación Excel
- Carga de planillas Excel mediante arrastrar y soltar (Drag and Drop) con soporte extendido y barra de progreso en tiempo real.
### Seguridad y Operaciones
- Acceso protegido por PIN de seguridad para operaciones administrativas sensibles.
- Soporte para adjuntos y comprobantes en arqueos y movimientos de caja.
- Visualización de bitácora técnica de sincronización en vivo.
### Facturación e Interfaz de Usuario
- Rediseño de la cabecera de comprobantes y facturas con logo dinámico, datos de contacto y CAE.
- Prevención de desbordamientos visuales (overflow) en pantallas de bajas resoluciones y ventanas reducidas.
- Soporte transparente para canales de actualización estable y beta.

## [1.8.5] - 2026-09-06
### Agregado
- Botón de refresco manual en el catálogo.
- Soporte para escanear códigos de barras desde el móvil hacia el formulario de producto de PC en tiempo real.
- Formulario móvil nivelado con todos los campos de la PC.

## [1.8.4] - 2026-09-03
### Gran Actualizacion (Mejoras desde v1.4.4)
- **Soporte Oficial para App Movil:** Nuevo modulo API para control de stock, lectura de codigos de barra y ventas desde el celular.
- **Acceso Remoto y 4G:** Soporte nativo para Cloudflare Tunnels (Smart Auto-Fallback), permitiendo conectar el celular desde cualquier lugar sin configurar IPs.
- **Sincronizacion Ultra Rapida:** Las ventas hechas con el celular o la PC se reflejan al instante en todos los dispositivos conectados.
- **Seguridad y Licencias Anti-Pirateria:** Sistema de validacion de licencias integrado con pantalla de bloqueo.
- **Actualizaciones 100% Automaticas:** Sistema continuo e inteligente para el servidor y la caja (con soporte para rutas locales dinamicas).
- **Mejoras de Estabilidad en Red:** Correccion de conexion 4G lenta y soporte para Websockets en cualquier subdominio (ej. api-cliente).
- **Adaptabilidad de Pantallas:** Las pantallas de Cheques y Reportes ahora se adaptan perfectamente sin errores graficos al achicar la ventana al minimo.
- **Manejo de Errores Mejorado:** Interfaz pulida con notificaciones profesionales flotantes al crear categorias o marcas.
