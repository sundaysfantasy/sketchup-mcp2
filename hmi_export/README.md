# HMI Export (SketchUp)

Exporta imagini PNG pentru ecrane HMI 3D (EasyBuilder): un fundal si cate o imagine transparenta pentru fiecare stare a fiecarui obiect, plus `pozitii.csv`.

## Folosire

**1. Marcare (o data, in model).** Click dreapta pe un grup sau o componenta -> HMI:
- `Dinamic` -> tip (din tabelul de stari, sau `fara stari` = o singura imagine in culorile din model);
- `Static` = scoate marcajul;
- prima linie arata starea obiectului (`Stare: ✓ Dinamic (P)` / `Stare: static`).

Marchezi doar ce isi schimba culoarea (pompe, vane, senzori), la orice adancime; grupurile de statii/zone nu se marcheaza si raman in fundal. Obiectele dinamice trebuie sa aiba nume de instanta (Entity Info -> Instance): din nume iese numele fisierului. Marcajul e un atribut pe instanta (dictionarul `SC_HMI`: `dinamic`, `tip`), un pas de Undo. Marcarea ca Static nu sterge nimic pe loc.

**2. Verificare (fara schimbari in model).**
- Extensions -> HMI Export -> **Arata dinamicele**: chenar colorat pe tip in jurul fiecarui obiect dinamic vizibil acum, cu numele si tipul; rosu = fara nume sau nume duplicat. Esc = iesire.
- **Selecteaza toate dinamicele**: le selecteaza (doar cele vizibile acum).
- **Setari...** -> tab-ul Obiecte dinamice: lista de control (nume, tip, cale, vizibil acum); aici se poate schimba tipul.

**3. Export.**
- **Export complet**: fundal + toate obiectele dinamice vizibile in scena de export. Fisierele obiectelor care nu mai sunt dinamice/vizibile se sterg din folderul scenei.
- **Export selectie**: doar obiectele dinamice din selectia SketchUp (si din grupurile selectate, de ex. o statie intreaga). Restul fisierelor raman. Obiectele selectate care nu se vad in scena se sar si apar in mesaj. Refuzat daca lista obiectelor dinamice din scena s-a schimbat de la ultimul export (atunci Export complet) sau daca s-a schimbat amprenta (camera, rezolutie, supersampling, stil, colorare stari, taiere parti acoperite). Obiectele cu tip schimbat se refac automat.
- Inainte de pornire apare un rezumat (scena, folder, ce se randeaza) cu OK / Cancel.
- Setarile se citesc din `hmi_export.json` la fiecare export. Butoanele din fereastra salveaza intai; daca fisierul s-a schimbat de cand ai deschis fereastra, nu il suprascriu, ci il reincarca.

**Scena de export** se aplica toata: camera, tag-urile si folderele de tag-uri vizibile, obiectele ascunse. Scena trebuie sa existe si sa fie salvata cu tag-urile (Scenes -> "Visible Tags"). "Vizibil" = obiectul si toti parintii nu sunt ascunsi, iar tag-urile lor (si folderele) sunt vizibile in scena. Starea modelului se pune la loc dupa fiecare randare si la final, eroare sau oprire.

**Reguli:** nume unice intre obiectele dinamice vizibile in scena (si ca fisier, fara diferente de majuscule); un obiect dinamic nu poate fi in interiorul altui obiect dinamic.

**Marcaje vechi** (0.8 si mai vechi): la prima actiune pe model se convertesc o data: `export_bak = true` -> Dinamic (cu `tip`), apoi `export = true` -> Dinamic, `export = false` -> Static; cheile vechi se sterg.

Exportul ruleaza pe pasi, cu progres in bara de stare (si in fereastra, daca e deschisa). Nu modifica modelul cat ruleaza.

## Iesire

- `BG.png`: cadrul intreg, fara obiectele dinamice (transparent daca `fundal_transparent` e true).
- `<nume>_<stare>.png` (sau `<nume>.png` fara stari): decupate, toate starile unui obiect au aceeasi pozitie si marime. In numele de fisier diacriticele se elimina, iar caracterele care nu sunt litera, cifra, `.`, `_` sau `-` devin `_`.
- `pozitii.csv`: `obiect;stare;fisier;x;y;latime;inaltime;ordine`, x/y fata de coltul stanga-sus al fundalului; `obiect` = numele din model; `ordine` = ordinea de asezare in EasyBuilder (1 = cel mai departe de camera, se pune primul, dedesubt).
- `export_hmi.json`: starea ultimului export (amprenta cadrului, obiecte, fisiere), folosita la exportul partial.

## Configurare

Setarile se editeaza in tab-ul Setari si se salveaza in `C:\Claude\HMI\hmi_export.json`. Cheile lipsa iau valoarea implicita.

| Cheie | Implicit | Ce face |
|---|---|---|
| `scena` | `HMI` | scena de export: camera, tag-uri, obiecte ascunse; trebuie sa existe si sa aiba tag-urile salvate |
| `latime`, `inaltime` | 1536, 864 | marimea cadrului in pixeli |
| `folder` | `C:/Claude/HMI/{model}/{scena}` | folderul de iesire; `{model}` = numele fisierului .skp, `{scena}` = scena de export (un folder pe scena, cu propriul `export_hmi.json`); trebuie sa fie sub `C:\Claude` |
| `fundal_transparent` | `true` | cer si culoarea de fundal eliminate din `BG.png` |
| `margine_px` | 2 | margine in jurul fiecarui obiect decupat |
| `taie_acoperite` | `true` | partile obiectului acoperite in model de geometrie statica devin transparente (vezi mai jos) |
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

## Obiecte in spatele geometriei statice

Fiecare stare se randeaza cu obiectul izolat, deci imaginea il arata intreg. Pus peste `BG.png`, ar iesi in fata unei tevi sau a unui perete care il acopera in model. Cu `taie_acoperite` = true (implicit), extensia calculeaza o masca de acoperire pentru fiecare obiect:

1. o randare cu toate obiectele dinamice ascunse (o data pe export);
2. pentru fiecare obiect, o randare cu obiectul vopsit magenta, celelalte obiecte dinamice ascunse si geometria statica vizibila.

Ambele se fac in modul umbrit simplu (`RenderMode` 2, fara culoare pe tag, fara umbre), indiferent de stil. Unde cele doua randari difera, obiectul se vede; unde sunt identice, e acoperit. Masca se calculeaza la rezolutia mare si se micsoreaza, deci taietura are margini fine. Alfa fiecarei stari se inmulteste cu masca: partea acoperita devine transparenta, iar in HMI se vede geometria din fundal. Masca e una pe obiect, comuna tuturor starilor (starile doar recoloreaza).

- Doua obiecte dinamice care se suprapun nu se taie intre ele: le asezi in EasyBuilder dupa coloana `ordine` (distanta pe directia de privire pana la centrul obiectului).
- Geometria statica transparenta (sticla) e tratata ca opaca.
- Un obiect acoperit complet primeste imagini transparente si un mesaj la final.
- Costul: o randare in plus pe obiect si una pe export.
- Optiunile schimbate pentru masca (`RenderMode`, `DisplayColorByLayer`, umbrele) se pun la loc dupa fiecare randare si la final, eroare sau oprire.
- Setarea intra in amprenta exportului: dupa schimbarea ei, exportul partial e refuzat pana la un export complet (la fel dupa upgrade de la 0.7.0).

## Colorare stari pe linii (stiluri line-art)

Intr-un stil line-art (de exemplu `RenderMode` 5 monochrome, suprafete bleumarin, muchii cyan, silueta groasa) materialele nu se vad, deci recolorarea suprafetelor nu schimba imaginea. Cu `colorare_stari` = `linii`, la randarea unei stari cu culoare se seteaza, doar pentru acea randare, `EdgeColorMode` = 1 (culoare unica) si `ForegroundColor` = culoarea starii. Starile cu `culoare: null` pastreaza liniile din stil. Materialele nu se modifica.

- Culorile din tabelul de stari sunt aceleasi in ambele moduri.
- `BG.png` se randeaza mereu cu liniile din stil.
- `EdgeColorMode` si `ForegroundColor` se pun la loc dupa fiecare randare si la final, la eroare sau la oprire.
- Setarea intra in amprenta exportului: dupa schimbarea ei, exportul partial e refuzat pana la un export complet. Un export facut cu 0.6.0 (fara aceasta cheie in amprenta) cere tot un export complet inainte de primul export partial.
- Transparenta: in monochrome suprafetele au culoare fixa, la fel pe randarea neagra si pe cea alba, deci ies opace; muchiile si conturul netezite peste fundal ies semitransparente, cu culoarea reala a liniei.

## Cum se obtine transparenta

Fiecare imagine se randeaza de doua ori, pe fundal negru si pe fundal alb (BMP). Din diferenta rezulta opacitatea si culoarea reala a fiecarui pixel, inclusiv pe marginile netezite; PNG-ul RGBA se scrie direct. Cu `supersampling` > 1 randarile se fac la rezolutie mai mare si se micsoreaza prin medie pe blocuri inainte de calcul. Metoda nu depinde de exportul transparent al SketchUp, care pe 2021 nu da canal alfa utilizabil.
