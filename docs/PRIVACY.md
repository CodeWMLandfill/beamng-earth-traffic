# Earth Traffic: privacy

Earth Traffic sends nothing on its own. Bug reports go only when you press Send. Stats go only if you say Yes.

Owner and contact: **DeRamp**, through [GitHub issues](https://github.com/DeRamp/beamng-earth-traffic/issues).

## Bug reports

Press **Ctrl + Alt + B** (or **Report a bug** in the Traffic tab of the ESC menu), say what went wrong, and press Send.

**Public, as a GitHub issue:** what you wrote, the category, the mod, game and BeamNG.Earth versions, the map, your
car, the region (such as US-UT), your speed, FPS, how many traffic cars were near, and the mod's own error lines.

**Private, only for the developer, if you tick them:** the mod's logs, the game's warnings, your exact GPS position,
and a screenshot. They are kept 90 days, then deleted.

Before anything is sent, your user name, emails, Steam ids and IP addresses are removed. A copy of each report is
saved in `settings/hwTraffic/reports/` in your BeamNG user folder.

A random number on your PC, used only for reports, limits each player to three reports a day.

## Stats (only after Yes)

A small window asks once, a few seconds into your first drive (also in the Traffic tab). Closing it counts as No.

- Once a game: a random install number kept on your PC, the versions and the day. It counts players. It is sent
  alone, never with anything else.
- A random session number, new each time you start the game.
- Minutes driven on highways per region (country and state, such as US-UT, never a position), and how good the
  traffic data was there.
- The mod's errors: a short code and up to 200 letters, cleaned as above.

Every message is also saved word for word in `settings/hwTraffic/logs/stats_sent.jsonl`.

**Turn it off:** Traffic tab, **Anonymous stats** off. Nothing more is sent and the install number is deleted.

Stats are kept 12 months. There is no "delete my stats": they carry no name to look them up by.

## Where it goes

Reports and stats go through the **Traffic helper**, a small program that runs beside the game in BeamNG.Earth,
to a Cloudflare server run by DeRamp (shared with Earth Rally). Your IP address reaches the server with each message,
as with any internet request. The server never reads or stores it, and request logs are off.

Without the helper, **Send** opens a prefilled GitHub form in your browser instead, and stats stay on your PC.
