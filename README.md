# STOP! 🛑✏️ — Alto el lápiz

Juego de STOP («Alto el lápiz», «Tutti frutti», «Basta») en tiempo real, hecho con
Phoenix LiveView. Todo en memoria: sin base de datos y sin registro.

- **Salas de amigos**: quien crea la sala elige las categorías (mín. 3, máx. 12),
  las rondas y el tiempo. Se comparte con un código de 6 letras o un enlace.
- **Partida rápida**: 10 categorías aleatorias, de 2 a 8 jugadores con el mismo idioma.
- **Idiomas**: español e inglés (la arquitectura admite más). Diccionarios por
  categoría e idioma en `priv/dictionaries/`.
- **Validación**: la palabra debe empezar por la letra de la ronda y existir en el
  diccionario de su categoría. Es tolerante con plurales, género, fonética y erratas.
- **Puntos**: 10 si la respuesta válida es única, 5 si está repetida, 0 si es
  inválida o está vacía. Quien termina primero pulsa ¡STOP! y el resto tiene 10 s.
- **Tras cada ronda**: tabla con las respuestas de todos y sus puntos. Al final,
  clasificación y desglose por rondas.
- **Reconexión**: si se cae la conexión o recargas, vuelves a tu partida.

## Desarrollo

Requisitos: Elixir 1.17+ y Erlang/OTP.

```bash
mix setup
mix phx.server
```

Abre <http://localhost:4000>. Usa `PORT=xxxx mix phx.server` para otro puerto.

Antes de hacer commit: `mix precommit` (compila con warnings como errores,
formatea y pasa los tests).

## Diccionarios

- `priv/dictionaries/{all,es,en}/<categoria>.tsv`: diccionarios que usa el juego
  (32 categorías, ver `Stop.Games.Category`). `Stop.Games.Dictionary` los carga
  en ETS al arrancar.
- `data/dictionaries/curated/<locale>/<categoria>.txt`: listas curadas a mano.
- `mix stop.dict.build [categorías] [--refresh]`: regenera los `.tsv` a partir de
  las listas curadas, Wiktionary, GeoNames, Wikidata y el censo de EE. UU. Las
  descargas se cachean en `data/dictionaries/cache/` (fuera de git).

## Producción

El `Dockerfile` construye una release que corre con el usuario `nobody`. No
necesita base de datos. Variables de entorno:

| Variable | Descripción |
| --- | --- |
| `SECRET_KEY_BASE` | Obligatoria. Genera una con `mix phx.gen.secret`. |
| `PHX_HOST` | Dominio público (p. ej. `stop.example.com`). |
| `PORT` | Puerto HTTP (por defecto `4000`). |

```bash
docker build -t stop .
docker run -p 4000:4000 -e SECRET_KEY_BASE=... -e PHX_HOST=localhost stop
```

`config/prod.exs` no activa `force_ssl`: se asume un proxy inverso que termina el
TLS por delante. Si sirves la app directamente, actívalo allí.

El estado de las partidas vive en memoria, así que hay que usar una sola réplica
(varias requerirían clustering de nodos y sesiones fijas).

## Estructura

- `lib/stop/games/`: `Category`, `Dictionary`, `Scoring`, `GameServer` (un
  proceso por partida), `Manager` y `Matchmaking`.
- `lib/stop_web/live/`: `HomeLive` (portada, crear, unirse, partida rápida) y
  `RoomLive` (sala, ronda, revisión, final).
- Identidad sin login: un `player_id` en `localStorage` (`assets/js/app.js` y
  `StopWeb.PlayerHook`).

## Licencia

Código bajo licencia [MIT](LICENSE). Los diccionarios incluyen datos de
Wiktionary (CC BY-SA 4.0) y otras fuentes, y las fuentes tipográficas van bajo
la SIL OFL 1.1: ver [`NOTICE.md`](NOTICE.md).
