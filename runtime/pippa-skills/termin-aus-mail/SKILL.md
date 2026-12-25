---
name: termin-aus-mail
description: Schlägt eine Mail einen Termin vor, Kalender prüfen, eintragen und die Antwort als Entwurf anlegen.
disable-model-invocation: true
pippa-label: Appointment from a Mail
pippa-label-de: Termin aus einer Mail
pippa-prompt: This mail suggests an appointment. Do I have time, and what should I reply?
pippa-prompt-de: In dieser Mail geht es um einen Termin. Habe ich Zeit, und was soll ich antworten?
pippa-needs: Needs a mail; looks into your Calendar
pippa-needs-de: Braucht eine Mail; schaut in deinen Kalender
pippa-uses: mac
---
Nur wenn die Person einen Termin aus dieser Mail eintragen oder auf die Mail antworten will (oder der Knopf dafür gedrückt wurde): Schlägt die Mail einen Termin vor und soll er eingetragen werden, wenn frei, zuerst mcp__pippa__calendar_add mit if_free: true (Pippa prüft den Kalender), dann passend dazu die Antwort mit mcp__pippa__mail_draft (reply_to: Pfad der Mail, oder selected für die in Mail ausgewählte). Ist die Zeit belegt: sagen, womit, die Antwort mit mcp__pippa__mail_draft anlegen und fragen, ob du den Termin trotzdem eintragen sollst. Fragt die Person nur, was in der Mail steht, beantworte nur ihre Frage, trag nichts ein, leg keinen Entwurf an und biete am Ende in einem Satz an, den Termin einzutragen oder eine Antwort zu entwerfen. Du änderst keine Datei und verschickst nichts.
Answer in the language of the person.
