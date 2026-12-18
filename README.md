# Notifications Copier per macOS

Utility SwiftUI per la barra dei menu, ispirata a
[Notifications Copier per GNOME](https://github.com/giaffa86/notifications-copier).
Rileva OTP, PIN e token alfanumerici nelle nuove notifiche e copia il codice negli
appunti. Le parole chiave e gli intervalli di lunghezza si possono modificare
dal menu. La rilevazione resta in pausa fino alla prima attivazione.

## Installazione

1. Compila il bundle seguendo le istruzioni qui sotto, sposta **Notifications Copier.app** in Applicazioni e aprila.
2. Dall’icona degli appunti nella barra dei menu, attiva **Copia automaticamente**.
3. Se l’app segnala che l’accesso non è disponibile, apri **Impostazioni di Sistema →
   Privacy e sicurezza → Accesso completo al disco** e aggiungi l’app. Se macOS
   lo richiede, chiudi e riapri l’app dopo aver concesso il permesso.
4. Fai arrivare una notifica nuova contenente, ad esempio, «Il tuo codice è 123456».
   Il menu indica l’avvenuta copia. Usa **⌘V** per incollare il codice.

Il bundle è universale (Apple Silicon e Intel), con destinazione macOS 15 o
successivo. È firmato ad hoc per uso locale e non è notarizzato.

## Incolla automatica

Attiva **Incolla nel campo di testo attivo** dal menu e autorizza Notifications
Copier in **Privacy e sicurezza → Accessibilità**. Quando arriva il codice,
l’app prova a inserirlo nel campo di testo attivo. I campi protetti e i campi
che non consentono la modifica tramite Accessibilità vengono saltati. Il codice
resta disponibile negli appunti.

## Lettura e riservatezza

L’app legge il database SQLite del Centro Notifiche in sola lettura quando
macOS segnala una scrittura. Un controllo ogni 10 secondi recupera eventuali
eventi persi, anche quando il sistema ricrea i file. Apple usa un formato privato per
questo database, che può cambiare tra versioni di macOS.
[Formato del database del Centro Notifiche](https://github.com/ydkhatri/mac_apt/wiki/NOTIFICATIONS).

Quando trova più corrispondenze nello stesso controllo, copia l’ultima.
La copia sostituisce il contenuto corrente degli appunti. Le altre app con
accesso agli appunti possono leggere il codice. L’app non usa la rete e non
salva uno storico. Conserva l’ultimo codice copiato in memoria durante
l’ascolto per evitare copie ripetute entro 90 secondi.

## Compilazione dai sorgenti

Con gli strumenti a riga di comando di Xcode, esegui `./build.sh` dalla
cartella dei sorgenti. Per scegliere la destinazione puoi passare il percorso
del bundle come argomento.

## Parole chiave per lingua

Dal menu **Parole chiave per lingua** puoi attivare e configurare Italiano,
English, Español, Français, Deutsch, Português e Nederlands. Sono attivi
di default. Puoi aggiungere altre lingue dal menu usando il codice lingua,
per esempio `pl`, e compilare il relativo dizionario. Separa parole e frasi con virgole. Il rilevatore privilegia i codici
che seguono una frase configurata. Se nella stessa notifica più codici restano
ugualmente plausibili, la salta. Se nella stessa lettura rileva codici distinti
da notifiche diverse, copia il più recente e sospende l’incolla automatica per
quella lettura.

## Licenza

Il progetto è distribuito con licenza GNU GPL v3. Il logo originale proviene
dal [progetto GNOME](https://github.com/giaffa86/notifications-copier).
Il file `LICENSE` contiene il testo della licenza.

## Aggiornamento da GitHub

Dalla cartella del repository, scarica gli aggiornamenti e ricompila il bundle.

```sh
git pull --ff-only
./build.sh
```

Dopo una compilazione riuscita, chiudi **Notifications Copier** dal menu
dell’app. In Finder, trascina il nuovo **Notifications Copier.app** in
**Applicazioni**, conferma la sostituzione e riapri l’app.

La firma ad hoc cambia a ogni nuova compilazione. Se dopo la sostituzione
macOS blocca la lettura delle notifiche, rimuovi e aggiungi di nuovo l’app in
**Impostazioni di Sistema → Privacy e sicurezza → Accesso completo al disco**.
Se usi l’incolla automatica, controlla anche **Accessibilità**. Riapri l’app
dopo aver rinnovato i permessi.
