# HMI Export (SketchUp)

Exporta imagini PNG pentru ecrane HMI 3D (EasyBuilder): un fundal si cate o imagine transparenta pentru fiecare stare a fiecarui obiect, plus `pozitii.csv`.

## Folosire

1. Obiectele HMI sunt grupuri sau componente cu numele de instanta `HMI_<tip><nr>` (Entity Info -> Instance), de exemplu `HMI_P01`, `HMI_FT02`. Tipul (`P`, `FT` ...) alege lista de stari.
2. Camera vine din scena setata in configurare (implicit `HMI`); daca scena lipseste, se foloseste camera curenta.
3. Extensions -> HMI Export -> Export (deschide fereastra si porneste exportul cu setarile salvate) sau Setari... (fereastra cu toate setarile si butonul Salveaza si exporta).

Exportul ruleaza pe pasi (randare / decupare pe fiecare obiect si stare), cu bara de progres si buton Opreste in fereastra. Nu modifica modelul cat ruleaza.

Modelul nu se modifica: ascunderea si recolorarea se fac in operatii anulate imediat dupa fiecare randare.

## Iesire

- `BG.png`: cadrul intreg, fara obiectele HMI (transparent daca `fundal_transparent` e true).
- `<TAG>_<stare>.png`: decupate, toate starile unui obiect au aceeasi pozitie si marime.
- `pozitii.csv`: `obiect;stare;fisier;x;y;latime;inaltime`, x/y fata de coltul stanga-sus al fundalului.

## Configurare

Setarile se editeaza din fereastra Extensions -> HMI Export -> Setari... si se salveaza in `C:\Claude\HMI\hmi_export.json`. Cheile lipsa iau valoarea implicita.

| Cheie | Implicit | Ce face |
|---|---|---|
| `scena` | `HMI` | scena din care se ia camera |
| `latime`, `inaltime` | 1536, 864 | marimea cadrului in pixeli |
| `folder` | `C:/Claude/HMI/{model}` | folderul de iesire; `{model}` = numele fisierului .skp; trebuie sa fie sub `C:\Claude` |
| `prefix` | `HMI_` | prefixul numelui de instanta |
| `fundal_transparent` | `true` | cer si culoarea de fundal eliminate din `BG.png` |
| `margine_px` | 2 | margine in jurul fiecarui obiect decupat |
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

Tipurile fara intrare proprie folosesc `implicit`.

## Cum se obtine transparenta

Fiecare imagine se randeaza de doua ori, pe fundal negru si pe fundal alb (BMP). Din diferenta rezulta opacitatea si culoarea reala a fiecarui pixel, inclusiv pe marginile netezite; PNG-ul RGBA se scrie direct. Cu `supersampling` > 1 randarile se fac la rezolutie mai mare si se micsoreaza prin medie pe blocuri inainte de calcul. Metoda nu depinde de exportul transparent al SketchUp, care pe 2021 nu da canal alfa utilizabil.
