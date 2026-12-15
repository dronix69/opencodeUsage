# Changelog

Todos los cambios relevantes de este plugin se documentan aquí.

El formato sigue [Keep a Changelog](https://keepachangelog.com/es-ES/1.1.0/)
y el versionado [Semantic Versioning](https://semver.org/lang/es/).

## Sin publicar

### Corregido

- La estimación de coste vuelve a funcionar con el catálogo actual de OpenCode
  (`models-dev:v7:catalog`, gzip+base64): se soportan tanto el formato nuevo en
  array como el antiguo `v2` con `.body`.
- La estimación separa el precio de los tokens de salida normales del precio de
  razonamiento (`output` vs `reasoning`).
- El panel muestra el motivo real cuando los límites no están disponibles
  (`No API key`, `curl is not installed.`, `Limits unavailable`, etc.) en lugar
  de decir siempre `No API key`.
- El gráfico de 7 días filtra por fecha en SQL en vez de agrupar todo el
  histórico.
- Panel: el desglose por proveedor muestra ahora el coste de cada proveedor en
  los últimos 7 días y sus tokens del mes, en lugar del total global repetido en
  todas las filas.
- Eliminados los ajustes **Mostrar tokens** y **Mostrar número de sesiones**, que
  no tenían efecto; también se quitaron sus entradas del README y las
  traducciones asociadas.
- Pie del panel: se elimina el atajo `R refresh`, que no existía, y se indica el
  intervalo real de actualización y que cada refresco consulta opencode.ai.
- Descripción del plugin, ajuste de intervalo y README: aclaran que cada refresco
  envía la clave de OpenCode Go de `auth.json` a `opencode.ai` para leer los
  límites de suscripción.
- Tamaños fijos del panel (tarjetas, insignias, gráfico y barras) reemplazados por
  tokens de `Theme`.

- `plugin.json`: la URL de `$schema` apuntaba a `AvengeMedia/DankMaterialShell`,
  repositorio que ya no existe (404). Ahora apunta al esquema del repositorio
  actual de Dux Shell.
- Eliminado `translations/es.tmp.json`, un archivo temporal vacío que se había
  colado en el repositorio.
- El contador local de tokens Go de 5 h ahora usa la misma ventana que la API
  (`resetsAt` menos 5 h) en lugar de una ventana móvil desde la hora actual, que
  incluía uso fuera del cupo.
- El porcentaje de 5 h muestra `<1%` cuando la API devuelve 0 pero el contador
  local encuentra tokens, para no dar la impresión de que no hubo uso.
- La fila de 5 h muestra también el número de respuestas de la ventana: el cupo
  de OpenCode Go se mide en peticiones, así que es el dato que explica el
  porcentaje de la API.
- Corregido el error `Cannot read property 'date' of undefined` que el tooltip
  del gráfico escribía en el registro cada minuto cuando el índice apuntaba
  fuera de los datos tras un refresco.
- El coste dejó de mostrarse en `0`: desde OpenCode 2.2 el campo `cost` de cada
  mensaje se guarda en `0` incluso con modelos de pago. Ahora, cuando vale `0`,
  el coste se estima desde los tokens del mensaje y los precios de models.dev que
  OpenCode cachea en la tabla `kv`. Los mensajes que sí traen coste lo conservan.
  El total estimado se marca con `~` y un aviso en el panel.
- Lectura de `opencode.db` compatible con el esquema nuevo de OpenCode: los
  tokens se consultan ahora en `session_message` (la tabla `message` dejó de
  recibir escrituras tras la migración), por lo que el gráfico dejó de
  registrar el uso de los últimos días.

### Cambiado

- El indicador de la barra muestra los tokens consumidos hoy, no el acumulado de 7 días.
- El gráfico usa una escala de raíz cuadrada para hacer visibles los días de menor uso.

### Añadido

- Ajuste `Show Cost in Bar` para mostrar el coste de hoy en la barra en lugar de los tokens.
- Conteo local de tokens Go en las últimas 5 horas junto al porcentaje de la API.
- Tooltip con fecha y tokens al pasar el cursor por cada punto del gráfico.

## 1.1.0 - 2026-10-14

### Añadido

- Panel emergente rediseñado: tarjetas de resumen (tokens 7D, coste 7D, modelos),
  línea de reparto porcentual (hoy / 7D / 30D), desglose por proveedor con barra
  de progreso y gráfico de uso de los últimos 7 días.
- Límites reales de **OpenCode Go** (rolling 5 h, semanal y mensual) consultados a
  `https://opencode.ai/zen/go/v1/usage` con la clave de `auth.json`, con
  porcentaje consumido, barra y cuenta atrás de reinicio.
- Conteo de tokens de caché (lectura y escritura) en los totales y en las tarjetas.
- Ventana de 7 días móvil (rolling) en lugar de semana natural.
- Traducciones al español (`translations/es.json`).
- `README.md`, `README.en.md`, `CHANGELOG.md`, `LICENSE` (MIT) y `screenshot.png`.

### Cambiado

- Las ventanas de hoy / 7D / 30D se calculan por el timestamp de cada mensaje del
  asistente en `opencode.db`, no por la fecha de creación de la sesión.
- El indicador de la barra muestra los tokens de 7 días en lugar del coste de hoy.
- `plugin.json`: `author` → Daniel Ferrada, `dependencies` incluye `curl`.

## 1.0.0 - 2026-10-14

### Añadido

- Versión inicial: widget de barra y daemon que leen `opencode.db` (solo lectura)
  y muestran coste y tokens de hoy, la semana y el mes.
- Ajustes: intervalo de refresco, mostrar tokens, mostrar sesiones y alerta de
  coste diario.
