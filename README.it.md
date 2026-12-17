# Meeting Recorder

[English](README.md) · **Italiano**

App per Mac che registra le call di Microsoft Teams e le trascrive indicando chi parla. Funziona tutto sul tuo Mac: niente abbonamenti, e audio e testi non vengono inviati a nessun servizio.

![Finestra con una trascrizione di esempio](docs/finestra.png)

> **Stato: versione 0.2.0. Il tuo microfono viene registrato per tutta la call, anche quando sei in muto su Teams.** L'app usava l'API locale di Teams per sapere quando sei in muto, ma Microsoft [l'ha ritirata il 30 giugno 2026](https://mc.merill.net/message/MC1266901), e il Mac non espone il muto di Teams in altro modo. Il rispetto del muto arriverà in una prossima versione.
>
> Rilevamento della call, popup e registrazione degli altri funzionano in una call reale. Trascrizione, divisione delle voci e rimozione dell'eco sono state provate solo con audio sintetico.

## Cosa fa

- **Ti ricorda di registrare.** Quando inizia una call su Teams compare un popup con *Registra* e *Ignora*. Non parte nulla senza il tuo clic, e a fine call si ferma da sola.
- **Registra te e gli altri su tracce separate**, senza driver audio aggiuntivi e senza bot che entrano nella call.
- **Registra anche in muto, per ora.** Il microfono è registrato per tutta la call, anche quando sei in muto su Teams (vedi *Stato*).
- **Funziona anche con le casse.** Le voci degli altri riprese dal microfono vengono tolte prima della trascrizione.
- **Trascrive in italiano e inglese**, riconoscendo la lingua della call.
- **Distingue le voci**: *Io*, *Persona 1*, *Persona 2*… Puoi rinominarle e, se il conteggio automatico sbaglia, indicare quante persone parlano.
- **Tiene un archivio** con ricerca, riascolto da un punto preciso e un file Markdown per ogni call.

## Requisiti

- Mac con chip Apple e macOS 14.4 o successivo (provata su M2 con macOS 27.2)
- Microsoft Teams (nuova versione)
- Per compilare: Command Line Tools con Swift 6.2 o successivo. Xcode completo non serve.

## Installazione

```bash
xcode-select --install   # solo se non hai già i Command Line Tools
./scripts/build-app.sh
cp -R "dist/Meeting Recorder.app" /Applications/
open "/Applications/Meeting Recorder.app"
```

Alla prima trascrizione vengono scaricati i modelli da Hugging Face (circa 630 MB) e preparati per il tuo Mac: può volerci qualche minuto. Dopo non serve più internet.

### Primo avvio

1. **Concedi i permessi.** Alla prima registrazione macOS chiede l'accesso al microfono e all'audio di sistema.
2. **Facoltativo:** dal menu nella barra in alto attiva *Apri all'avvio del Mac*. Il popup compare solo se l'app è aperta.

Se ricompili l'app, macOS può chiedere di nuovo i permessi, perché non è firmata con un certificato Apple.

## Dove sono i file

Ogni call è una cartella in `~/MeetingRecorder`:

| File | Contenuto |
|---|---|
| `trascrizione.md` | Testo con nomi e orari |
| `audio.m4a` | Audio completo, circa 25 MB all'ora |
| `altri.m4a`, `parole.json` | Servono a ridividere le voci (altri 25 MB all'ora) |
| `call.json` | Dati usati dall'app |

I modelli sono in `~/Library/Application Support/MeetingRecorder`.

## Come funziona

| Passaggio | Tecnologia |
|---|---|
| Audio di Teams | Process tap di Core Audio |
| Inizio e fine call | Uso dell'audio da parte di Teams |
| Muto | Non ancora rilevato: l'API locale di Teams è stata ritirata e il Mac non espone il muto |
| Eco | Filtro adattivo di Kalman in frequenza, con la traccia di Teams come riferimento |
| Trascrizione | Whisper large-v3 turbo con [WhisperKit](https://github.com/argmaxinc/WhisperKit) |
| Parlato e voci | [FluidAudio](https://github.com/FluidInference/FluidAudio) |

Prove da riga di comando, con `MeetingRecorder` in `.build/release`:

```bash
MeetingRecorder --test-echo vicino.wav lontano.wav   # misura la rimozione dell'eco (WAV mono, 16 kHz)
MeetingRecorder --transcribe cartella                # trascrive io.caf e altri.caf
MeetingRecorder --voices cartella 3                  # ridivide le voci fra 3 persone
MeetingRecorder --monitor 30                         # mostra per 30 s cosa rileva di Teams
```

## Limiti noti

- Il microfono viene registrato anche quando sei in muto su Teams: quello che dici in muto finisce nella trascrizione.
- Solo Microsoft Teams. Zoom, Meet e Slack non sono rilevati.
- Con registrazioni brevi o voci simili il conteggio automatico può unire due persone: indica il numero in *Persone*.
- Una sola lingua per call.

## Idee per il futuro

- Elenco delle azioni da fare
- Riassunto della call

## Privacy e consenso

L'app non avvisa gli altri partecipanti. Informali prima di registrare, e verifica le leggi del tuo Paese e le regole della tua azienda.

Progetto indipendente, non affiliato a Microsoft.

## Versioni

Il numero della versione installata è nel menu *Aiuto* e nel menu dell'icona in alto. Le novità di ogni versione sono nel [CHANGELOG](CHANGELOG.md) ([in inglese](CHANGELOG.en.md)).

## Licenza

[MIT](LICENSE)
