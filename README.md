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
  Storage/      TrackStore su SQLite di sistema
  Export/       export GPX
SkiLikeTests/    test delle fasi e del verdetto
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

1. **Post-elaborazione** a fine giornata: smoothing (Kalman), segmentazione definitiva
   con la quota barometrica, statistiche (dislivello, velocità massima, numero di discese).
2. **Map matching** sulle piste e sugli impianti di OpenSkiMap (GeoJSON della stazione nel pacchetto dell'app)
   per avere il nome della pista e "raddrizzare" le risalite sul tracciato dell'impianto.
3. **Mappa offline** con MapLibre Native iOS (BSD) e tile PMTiles/MBTiles.
   Si mostra solo a sessione ferma.
