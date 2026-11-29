# HMI Export (SketchUp)

Exporta imagini PNG pentru ecrane HMI 3D (EasyBuilder): un fundal si cate o imagine transparenta pentru fiecare stare a fiecarui obiect, plus `pozitii.csv`.

## Folosire

1. Da nume de instanta obiectelor (Entity Info -> Instance), in orice conventie: `1.1PIT01`, `2MV01`, `HMI_P01`.
2. Extensions -> HMI Export -> Obiecte si setari... In tab-ul **Obiecte** apar toate grupurile si componentele cu nume, de la orice adancime:
   - **Export**: obiectul primeste imagini proprii si e scos din fundal. Ce nu e bifat ramane in fundal.
   - **Stari**: tipul din tabelul de stari, sau `(fara stari)` = o singura imagine in culorile din model. La bifare se propune tipul dupa primul grup de litere din nume care are rand in tabel (`1.1PIT01` -> `PIT`; `SP*` acopera `SPZ`, `SPK`).
   - **Refa**: obiectele refacute la exportul partial.
   - Click pe nume = selectie in model; `Export = selectia` / `Refa = selectia` iau obiectele din selectia SketchUp (Refa si din interiorul grupurilor selectate).
   - Bifele si tipurile se salveaza in model, ca atribute pe instante (dictionarul `SC_HMI`), deci merg cu fisierul .skp.
3. Camera vine din scena setata (implicit `HMI`); daca scena lipseste, se foloseste camera curenta.
4. Butoane de export:
   - **Export complet**: fundal si toate obiectele bifate.
   - **Export obiecte bifate la Refa**: doar imaginile lor si randurile lor din `pozitii.csv`; restul fisierelor raman.
   - **Export doar fundal**: dupa o modificare in model care nu e obiect bifat.

   La exportul partial: daca s-au schimbat camera, rezolutia, supersampling sau stilul fata de ultimul export, extensia refuza (pozitiile nu s-ar mai potrivi). Obiectele bifate sau debifate de la ultimul export si cele cu tip schimbat se refac automat, iar fundalul se reface cand se schimba lista. Fisierele obiectelor scoase din export se sterg.

Extensions -> HMI Export -> Export complet porneste direct exportul complet.

Exportul ruleaza pe pasi (randare / decupare pe fiecare obiect si stare), cu bara de progres si buton Opreste in fereastra. Nu modifica modelul cat ruleaza.

Ascunderea si recolorarea se fac in operatii anulate imediat dupa fiecare randare; singura modificare in model e salvarea bifelor (un pas de Undo).

Reguli: numele obiectelor bifate trebuie sa fie unice si sa dea nume de fisier diferite; un obiect bifat nu poate fi in interiorul altui obiect bifat.

## Iesire

- `BG.png`: cadrul intreg, fara obiectele bifate (transparent daca `fundal_transparent` e true).
- `<nume>_<stare>.png` (sau `<nume>.png` fara stari): decupate, toate starile unui obiect au aceeasi pozitie si marime. In numele de fisier diacriticele se elimina, iar caracterele care nu sunt litera, cifra, `.`, `_` sau `-` devin `_`.
- `pozitii.csv`: `obiect;stare;fisier;x;y;latime;inaltime`, x/y fata de coltul stanga-sus al fundalului; `obiect` = numele din model.
- `export_hmi.json`: starea ultimului export (amprenta cadrului, obiecte, fisiere), folosita la exportul partial.

## Configurare

Setarile se editeaza in tab-ul Setari si se salveaza in `C:\Claude\HMI\hmi_export.json`. Cheile lipsa iau valoarea implicita.

| Cheie | Implicit | Ce face |
|---|---|---|
| `scena` | `HMI` | scena din care se ia camera |
| `latime`, `inaltime` | 1536, 864 | marimea cadrului in pixeli |
| `folder` | `C:/Claude/HMI/{model}` | folderul de iesire; `{model}` = numele fisierului .skp; trebuie sa fie sub `C:\Claude` |
| `fundal_transparent` | `true` | cer si culoarea de fundal eliminate din `BG.png` |
| `margine_px` | 2 | margine in jurul fiecarui obiect decupat |
| `colorare_stari` | `suprafete` | cum se arata starile: `suprafete` = recolorarea materialelor obiectului; `linii` = culoarea starii pe muchii si contur (pentru stiluri line-art, vezi mai jos) |
| `stil` | gol | stil SketchUp folosit doar la export (gol = stilul curent); stilul initial se pune la loc dupa export |
| `supersampling` | 2 | randare la 1-4 ori rezolutia si micsorare: linii mai subtiri, margini mai fine, export mai lent |
| `stari` | vezi mai jos | stari pe tip; `culoare: null` = culorile din model |

```json
"stari": {
  "P":  [ {"nume": "stop", "culoare": null}, {"nume": "run", "culoare": "#2ecc40"}, {"nume": "fault", "culoare": "#ff4136"} ],
  "V":  [ {"nume": "inchis", "culoare": null}, {"nume": "deschis", "culoare": "#2ecc40"} ],
  "implicit": [ {"nume": "ok", "culoare": null}, {"nume": "alarm", "culoare": "#ff4136"} ]
}
```

Tipul poate contine `*` si `?` (wildcard, doar pentru propunerea automata). Obiectele cu un tip care nu exista in tabel folosesc `implicit`.

## Colorare stari pe linii (stiluri line-art)

Intr-un stil line-art (de exemplu `RenderMode` 5 monochrome, suprafete bleumarin, muchii cyan, silueta groasa) materialele nu se vad, deci recolorarea suprafetelor nu schimba imaginea. Cu `colorare_stari` = `linii`, la randarea unei stari cu culoare se seteaza, doar pentru acea randare, `EdgeColorMode` = 1 (culoare unica) si `ForegroundColor` = culoarea starii. Starile cu `culoare: null` pastreaza liniile din stil. Materialele nu se modifica.

- Culorile din tabelul de stari sunt aceleasi in ambele moduri.
- `BG.png` se randeaza mereu cu liniile din stil.
- `EdgeColorMode` si `ForegroundColor` se pun la loc dupa fiecare randare si la final, la eroare sau la oprire.
- Setarea intra in amprenta exportului: dupa schimbarea ei, exportul partial e refuzat pana la un export complet. Un export facut cu 0.6.0 (fara aceasta cheie in amprenta) cere tot un export complet inainte de primul export partial.
- Transparenta: in monochrome suprafetele au culoare fixa, la fel pe randarea neagra si pe cea alba, deci ies opace; muchiile si conturul netezite peste fundal ies semitransparente, cu culoarea reala a liniei.

## Cum se obtine transparenta

Fiecare imagine se randeaza de doua ori, pe fundal negru si pe fundal alb (BMP). Din diferenta rezulta opacitatea si culoarea reala a fiecarui pixel, inclusiv pe marginile netezite; PNG-ul RGBA se scrie direct. Cu `supersampling` > 1 randarile se fac la rezolutie mai mare si se micsoreaza prin medie pe blocuri inainte de calcul. Metoda nu depinde de exportul transparent al SketchUp, care pe 2021 nu da canal alfa utilizabil.
