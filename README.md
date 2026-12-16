# Ski Like (iOS)

Ti segue per tutta la giornata di sci e alla fine ti dà il **verdetto**.

Tracker per lo sci, offline e a basso consumo. Usa solo framework Apple:
CoreLocation, CoreMotion, SQLite di sistema e SwiftUI.
**Nessuna dipendenza esterna e nessuna licenza.**

## Setup

```bash
brew install xcodegen
xcodegen            # genera SkiLike.xcodeproj da project.yml
open SkiLike.xcodeproj
```

In Xcode scegli il tuo Team in *Signing* e se serve cambia il bundle id `com.paolocolombo.skilike`.
Background Mode "Location updates" e permessi (posizione, movimento) sono già impostati
in `project.yml`. Prova su **iPhone reale**: il simulatore non ha barometro.

Il `.xcodeproj` non è versionato. Se aggiungi file o cambi impostazioni,
fallo in `project.yml` e rilancia `xcodegen`.

### Test

```bash
xcodebuild test -scheme SkiLike -destination 'platform=iOS Simulator,name=iPhone 16'
```

I test di `PhaseDetector` simulano il barometro e girano anche sul simulatore.

## Struttura

```
SkiLike/
  App/          entry point SwiftUI e schermata principale
  Tracking/     Tracker (GPS + sensori) e PhaseDetector (logica delle fasi)
  Analysis/     DayAnalyzer (statistiche) e VerdictMaker (punteggio e frase)
  Map/          SkiMapView (WebView + file locali), DEM, GeoJSON, piste OSM, mappa della giornata
  Explore/      ricerca stazioni, download delle aree, mappe offline
  Web/          pagina della mappa 3D (MapLibre GL JS)
  Storage/      TrackStore su SQLite di sistema
  Export/       export GPX
SkiLikeTests/    test di fasi, verdetto, dati OSM, tile e GeoJSON
project.yml     definizione del progetto Xcode (XcodeGen)
```

## Il verdetto di fine giornata

A fine giornata l'app calcola: discese, risalite, dislivello (dal barometro), distanza in pista,
velocità massima e media, tempo sugli sci, sugli impianti e da fermo, discesa più lunga.

**Punteggio 0–100:**

| Voce | Peso | Punteggio pieno a |
|---|---|---|
| Dislivello in discesa | 40 | 8.000 m |
| Numero di discese | 20 | 20 |
| Efficienza (tempo in discesa / tempo totale) | 20 | 35% |
| Velocità massima | 20 | 80 km/h |

| Punteggio | Verdetto |
|---|---|
| 85–100 | 🏆 Leggenda della neve |
| 70–84 | 🥇 Giornata da campione |
| 50–69 | ⛷️ Bella sciata |
| 30–49 | 🙂 Giornata tranquilla |
| 0–29 | ☕️ Più rifugio che piste |

Si tara in `VerdictMaker` (`DayAnalyzer.swift`).

**Quando finisce la giornata:**
- premendo **Fine giornata**, oppure in automatico se:
  - sei fermo da 1 ora e la sosta è iniziata dopo le 15 (un pranzo lungo non chiude la giornata);
  - sei fermo da 2 ore a qualunque ora;
  - sono le 20.
- In automatico arriva una **notifica locale** con il verdetto (funziona offline).

La velocità massima è "robusta": conta il minimo su 3 campioni GPS consecutivi,
così un singolo picco sbagliato non ti regala i 130 km/h.

## Mappe 3D offline

La mappa è **MapLibre GL JS** (licenza BSD, in `SkiLike/Web/`) dentro una `WKWebView`.
La pagina legge solo file locali, serviti dall'app sullo schema `skimap://local/…`
(`LocalFileSchemeHandler` in `Map/SkiMapView.swift`): **nessuna rete dopo il download**.

Perché non MapLibre nativo: MapLibre Native per iOS non supporta ancora il terreno 3D, la versione JS sì.

### Esplora: cerca e scarica (online)

1. Scheda **Esplora**: cerca una stazione o una zona ("Cervinia", "Val Gardena"), autocompletamento Apple.
2. Premi **Scarica**: niente da scegliere. L'app parte dal punto trovato, cerca le piste attorno e, se
   piste e impianti escono dal bordo, allarga l'area in quella direzione finché li ha presi tutti
   (massimo circa 30 km di lato). Le richieste a Overpass vanno a blocchi di circa 10 km. Poi scarica:
   - piste, impianti, boschi, ghiacciai, laghi e roccia da **OpenStreetMap** (API Overpass);
   - cime e paesi con nome (OSM), per le etichette;
   - il **terreno** da **Mapterhorn** (tile Terrarium WebP 512 px, Copernicus 30 m + LiDAR nazionali
     ad alta risoluzione in Europa), fino a z16 per le aree piccole; se Mapterhorn non risponde,
     **Terrain Tiles di AWS** (circa 30 m). Il download va un livello di zoom alla volta e si ferma
     dove la zona non ha dati più dettagliati.
   L'area finale è quella di piste e impianti più un margine di montagna; tutto viene ritagliato lì.
3. La stazione finisce in **Le tue mappe offline**: aprila e navigala in 3D (inclinazione, rotazione,
   bussola, 2D/3D). Tocca una pista o un impianto per vederne nome e difficoltà. Scorri per cancellarla.

### La mappa della giornata

Dal verdetto, **Vedi la giornata sulla mappa**: la traccia (gialla in discesa, bianca tratteggiata in
risalita) sopra la mappa 3D della stazione scaricata che la contiene. Se non c'è, l'app propone
di scaricare la zona della giornata (serve la rete solo quella volta).

### Dati su disco

`Application Support/areas/<id>/`: `meta.json`, `pistes.geojson`, `landcover.geojson`, `dem/{z}/{x}/{y}.png`.
Una stazione pesa in genere qualche decina di MB, quasi tutto terreno. I nomi sulla mappa sono disegnati con i font del telefono: nessun file di font da scaricare.

### Provare la pagina della mappa senza iPhone

La pagina si può aprire in un browser servendo una cartella con `app/` (= `SkiLike/Web`), `area/<id>/` e `tmp/`:
`http://localhost:8000/app/index.html?area=<id>&track=<file>&mode=3d`.
Sul telefono si ispeziona da Safari → Sviluppo (la WebView è `isInspectable`).

## Come risparmia batteria

| Fase | Come viene rilevata | GPS |
|---|---|---|
| In pista | quota in calo (barometro) o velocità > 2 m/s | `Best`, un punto ogni 5 m |
| Impianto | salita costante > 0,3 m/s per 25 s | `HundredMeters`, un punto ogni 60 m |
| Fermo | quota piatta + CoreMotion "stationary" + velocità bassa per 60 s | `ThreeKilometers`: il chip GPS di fatto si spegne |

- Il **barometro** (`CMAltimeter`) costa quasi niente ed è lui a decidere le fasi.
- Da fermo **non** si chiama `stopUpdatingLocation()`: in background iOS sospenderebbe l'app
  e non potresti più farla ripartire. Si abbassa la precisione al minimo.
- `pausesLocationUpdatesAutomatically = false` per lo stesso motivo.
- I punti si scrivono su SQLite **a blocchi** (30 punti per transazione) e non uno alla volta.
- A differenza di Android, su iOS non c'è un "batching" esplicito dei fix
  (`allowDeferredLocationUpdates` è deprecato). Il risparmio viene da precisione e `distanceFilter`.

## Uso consigliato in montagna

- Avvia il tracking **prima di uscire dall'hotel** (con il wifi il primo fix GPS è più veloce).
- Poi puoi mettere la **modalità aereo**: il GPS continua a funzionare e la radio non cerca il segnale.
- Telefono nella **tasca interna**: il freddo scarica la batteria più di qualunque app.

## Tarature

Le soglie sono in `PhaseDetector.swift` (`liftClimb`, `descend`, `confirmTime`, ecc.).
Gli skilift (ancore) salgono più piano delle seggiovie: se non vengono riconosciuti,
abbassa `liftClimb` a 0,2.

## Dati salvati

`Application Support/skilike.sqlite`:
- `session`: inizio e fine
- `point`: lat, lon, quota GPS, precisioni, velocità, direzione, fase
- `baro`: quota relativa e pressione ogni 5 s (serve alla post-elaborazione)

Il file è accessibile anche a schermo bloccato, purché il telefono sia stato sbloccato almeno una volta dopo l'accensione.

## Prossimi passi

1. **Map matching** della traccia sulle piste e sugli impianti scaricati: nome di ogni discesa
   e risalite "raddrizzate" sul tracciato dell'impianto.
2. **Pendenza delle piste** colorata (come OpenSkiMap), calcolata dal terreno.
3. Verdetto: tono e pesi da rivedere dopo la prima giornata sulla neve.
