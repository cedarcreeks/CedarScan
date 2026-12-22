"""The CedarScan manual in English and Spanish, as PDF, from one source.

    python3 docs/manual/build_manual.py            (needs pdflatex; on a Mac, /Library/TeX/texbin)

Writes docs/manual/CedarScan_Manual_EN.pdf and CedarScan_Manual_ES.pdf. The pictures are in docs/manual/img: window
captures from the app's self-test and example scans of a 35 mm colour negative (© cedarcreeks, see NOTICE.md).
"""
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
VERSION = open(os.path.join(ROOT, "VERSION")).read().strip()
PDFLATEX = shutil.which("pdflatex") or "/Library/TeX/texbin/pdflatex"

PREAMBLE = r"""
\documentclass[11pt,a4paper]{article}
\usepackage[T1]{fontenc}
\usepackage[utf8]{inputenc}
\usepackage[%(babel)s]{babel}
\usepackage{lmodern}
\renewcommand{\familydefault}{\sfdefault}
\usepackage[margin=2.2cm]{geometry}
\usepackage{graphicx}
\usepackage{xcolor}
\usepackage{booktabs}
\usepackage{enumitem}
\usepackage{titlesec}
\usepackage{float}
\usepackage[hidelinks]{hyperref}
\definecolor{cedar}{HTML}{92552F}
\definecolor{charcoal}{HTML}{222222}
\titleformat{\section}{\Large\bfseries\color{charcoal}}{\color{cedar}\thesection}{0.8em}{}
\titleformat{\subsection}{\large\bfseries\color{charcoal}}{\color{cedar}\thesubsection}{0.6em}{}
\setlist{itemsep=2pt,topsep=4pt}
\setlength{\parskip}{5pt}
\setlength{\parindent}{0pt}
\newcommand{\ui}[1]{\textbf{#1}}
\newcommand{\pic}[3]{\begin{figure}[H]\centering\includegraphics[width=#2\linewidth]{#1}\par\small\color{darkgray}#3\end{figure}}
\begin{document}
\begin{titlepage}
\centering
\vspace*{3cm}
\includegraphics[width=4.5cm]{img/symbol_light.png}\par
\vspace{1cm}
{\fontsize{40}{44}\selectfont\bfseries CedarScan\par}
\vspace{0.3cm}
{\Large\color{cedar} %(by)s\par}
\vspace{1.2cm}
{\Large %(subtitle)s\par}
\vspace{0.6cm}
{\large %(manual)s · %(version_word)s %(version)s\par}
\vfill
{\small\color{darkgray} %(legal)s\par}
\end{titlepage}
\tableofcontents
\newpage
"""


def tex(lang):
    T = TEXTS[lang]
    head = PREAMBLE % dict(babel=T["babel"], by=T["by"], subtitle=T["subtitle"], manual=T["manual"],
                           version_word=T["version_word"], version=VERSION, legal=T["legal"])
    return head + T["body"] + "\n\\end{document}\n"


def build(lang, out_dir):
    work = tempfile.mkdtemp(prefix=f"cedarscan-manual-{lang}-")
    try:
        shutil.copytree(os.path.join(HERE, "img"), os.path.join(work, "img"))
        src = os.path.join(work, "manual.tex")
        open(src, "w", encoding="utf-8").write(tex(lang))
        for _ in range(2):  # twice, for the table of contents
            # pdflatex writes its messages in latin-1
            r = subprocess.run([PDFLATEX, "-interaction=nonstopmode", "-halt-on-error", "manual.tex"], cwd=work,
                               capture_output=True, text=True, encoding="latin-1")
            log = open(os.path.join(work, "manual.log"), encoding="latin-1").read()
            errors = [l for l in log.splitlines() if l.startswith("! ")]
            if r.returncode != 0 or errors:
                sys.exit(f"manual {lang}: pdflatex failed: {errors[:3] or r.stdout[-800:]}")
        pdf = os.path.join(work, "manual.pdf")
        if not os.path.exists(pdf):
            sys.exit(f"manual {lang}: no PDF")
        dest = os.path.join(out_dir, f"CedarScan_Manual_{lang.upper()}.pdf")
        shutil.copyfile(pdf, dest)
        undefined = re.findall(r"Reference `([^']+)' .* undefined", log)
        if undefined:
            sys.exit(f"manual {lang}: undefined references {undefined}")
        print(f"written {os.path.relpath(dest, ROOT)}")
    finally:
        shutil.rmtree(work, ignore_errors=True)


BODY_EN = r'''
\section{What CedarScan is}
CedarScan scans film and prints with an Epson scanner on a current Mac, the way Epson Scan did. Epson Scan is a 32-bit
app and stopped working after macOS 10.14; for many Epson scanners (Perfection V100, V200, V300, V500, V700/V750,
4990\ldots) Epson never made Epson Scan 2, and what is left is its \emph{Image Capture} (ICA) driver, which Apple's Image
Capture app drives with a handful of controls. CedarScan
uses that same driver and gives it Epson Scan's workflow back: document and film types, automatic frame detection,
48-bit scans, every resolution and Epson's corrections.

You need:
\begin{itemize}
\item a Mac with macOS 13 or later (made on Apple Silicon);
\item an Epson scanner supported by Epson's ICA Scanner Driver: 226 models, 48 with a film unit (section~\ref{sec:scanners}).
  So far it has been tried on the Perfection V100 Photo;
\item Epson's \emph{ICA Scanner Driver}, free from Epson.
\end{itemize}

\section{Installing}
\begin{enumerate}
\item \ui{Epson's driver.} Download \texttt{ESICA\_5.8.23.dmg} from Epson
  (\url{https://ftp.epson.com/drivers/ESICA_5.8.23.dmg}, 33\,MB, the same \ui{ICA Scanner Driver} for every model, or
  from your scanner's page at \url{https://epson.com/Support/sl/s}). Open it and run the installer. CedarScan cannot
  include it: Epson's licence does not allow passing it on.
\item \ui{CedarScan.} Download \texttt{CedarScan.dmg} from
  \url{https://github.com/cedarcreeks/CedarScan/releases/latest}, open it and drag \ui{CedarScan} onto the
  \ui{Applications} folder beside it. It runs on Apple Silicon and on Intel Macs, with macOS 13 or later.
\item \ui{First launch.} CedarScan is not registered with Apple, so macOS stops it once. Choose \ui{Done} (not
  \ui{Move to Bin}), open \ui{System Settings $\rightarrow$ Privacy \& Security}, find \emph{``CedarScan'' was blocked to
  protect your Mac} and click \ui{Open Anyway}, then \ui{Open Anyway} again and your password. On macOS 13--14,
  Control-click CedarScan in Applications and choose \ui{Open}. After that it opens like any other app.
\end{enumerate}

\section{The window}
\pic{img/window_preview.png}{0.98}{The window after a preview of a 35\,mm colour negative strip: the frames found on the strip, and the first one
large and positive below.}
\begin{itemize}
\item \ui{Left, the settings}: the original (document type), the destination (image type, resolution), Epson's
  adjustments and the file (folder, format, name, turning).
\item \ui{Right, the preview}: the scanner's whole area for that document type. Each frame found has an outline with
  a tick box and its number: the box includes or leaves out the frame; a click on the frame shows it below, large and
  positive; a drag draws your own area, and a right click removes one you drew. Below the frame shown large: the
  arrows to the next and the previous, \ui{Include in the scan}, and how to show it (\ui{Positive}, \ui{B\&W} for
  black-and-white negatives, \ui{As scanned}).
\item \ui{Bottom}: the scanner's state and name, messages, the language (English or Español), and the
  \ui{Preview} and \ui{Scan} buttons. While scanning, \ui{Scan} becomes \ui{Cancel}.
\end{itemize}
Only one program at a time can use a scanner: close Image Capture, Preview or another CedarScan first.

\section{Scanning film, step by step}
\begin{enumerate}
\item Put the film in its holder, emulsion side down, and the holder on the glass as your scanner's guide shows. On the
  V100, the light is in the lid: take the white document mat out of the lid before scanning film.
\item In \ui{Document type}, choose what the film is: \ui{Positive film} (slides), \ui{Colour negative},
  \ui{B\&W negative} or \ui{Film, not inverted} (section~\ref{sec:modes}).
\item Choose the \ui{Image type} and the \ui{Resolution} (section~\ref{sec:resolution}).
\item Press \ui{Preview}. On the V100 a preview of the film area takes about 45 seconds. CedarScan finds the frames of
  a 35\,mm strip and selects the ones with an image. With \ui{Frame crop} on \ui{Whole frame, with border} (the
  default) each frame goes from the gap before it to the gap after it, so nothing of the picture is cut: cameras expose
  a little more than 36 $\times$ 24\,mm, and you crop the border afterwards. \ui{36 $\times$ 24 mm} gives the nominal
  frame, with a margin you choose.
\item Check the frames. Click one to see it large and positive below the strip: a quick conversion of the preview, to
  choose (the arrow keys go to the next and the previous). Its box, at the top left of the frame on the strip, or
  \ui{Include in the scan} leaves it out or puts it back. Drag on the strip to draw an area the detection missed.
\item Press \ui{Scan}. Each selected frame becomes one file in the folder, numbered so that it never overwrites an
  earlier scan. On the V100, a frame at 600\,ppi and 48 bits took 24 seconds. \ui{Show in Finder} opens the folder.
\end{enumerate}

\section{Which film mode}\label{sec:modes}
For colour negative film there are two ways, and the pictures below are the same frame both ways.
\begin{itemize}
\item \ui{Colour negative}: Epson's driver inverts the film and removes the orange mask. You get a finished picture at
  once, with Epson's colour choices.
\item \ui{Film, not inverted}: the light that went through the film, as it is: orange and flat. Nothing is decided for
  you, so you convert it yourself, frame by frame or for the whole roll, in a negative converter (CedarLabs, Negative
  Lab Pro, darktable, \ldots). Choose 48-bit colour: the conversion stretches the tones, and 8 bits would show steps.
\end{itemize}
\pic{img/strip_raw.jpg}{0.98}{A 35\,mm colour negative strip, scanned not inverted (preview).}
\begin{figure}[H]\centering
\includegraphics[width=0.32\linewidth]{img/frame_raw.jpg}\hfill
\includegraphics[width=0.32\linewidth]{img/frame_epson_negative.jpg}\hfill
\includegraphics[width=0.32\linewidth]{img/frame_cedarlabs.jpg}\par
\small\color{darkgray}One frame at 600\,ppi: not inverted (left), \ui{Colour negative} by Epson's driver (middle), and
the not-inverted scan converted in CedarLabs, measured on the strip (right).
\end{figure}
\ui{B\&W negative} is inverted by the driver and scanned in greyscale. \ui{Positive film} (slides) is scanned as it is.

\section{Resolution}\label{sec:resolution}
The driver accepts many resolutions (on the V100, 19 from 50 to 4800\,ppi, and every value from 50 to 9600 while
scanning). The picker offers a short ladder instead, each step with the megapixels of a 35\,mm frame: 300, 600, 1200,
2400 and 3200\,ppi for film (from 150 for prints and documents). The V100's optical resolution is 3200\,ppi; the steps
above it come apart, as in Epson Scan, and are marked \emph{interpolated}: 4800, 6400 and 9600\,ppi, which the driver
scans itself, and 12800\,ppi, a 3200 scan enlarged four times (Lanczos). They add pixels rather than detail.

\begin{center}
\begin{tabular}{rrrrl}
\toprule
ppi & pixels of a 35\,mm frame & megapixels & 48-bit TIFF & for\\
\midrule
300 & 425 $\times$ 283 & 0.1 & 0.7\,MB & contact sheets\\
600 & 850 $\times$ 567 & 0.5 & 3\,MB & screen, proofs\\
1200 & 1701 $\times$ 1134 & 1.9 & 11\,MB & web, small prints\\
2400 & 3402 $\times$ 2268 & 7.7 & 44\,MB & prints up to about A4\\
3200 & 4535 $\times$ 3024 & 13.7 & 78\,MB & the most detail the V100 sees\\
4800 & 6803 $\times$ 4535 & 30.9 & 177\,MB & interpolated by the driver\\
6400 & 9071 $\times$ 6047 & 54.9 & 314\,MB & interpolated by the driver\\
9600 & 13606 $\times$ 9071 & 123.4 & 706\,MB & interpolated by the driver\\
12800 & 18142 $\times$ 12094 & 219.4 & 1.2\,GB & interpolated (enlarged)\\
\bottomrule
\end{tabular}
\end{center}
For prints and documents on the glass, 300\,ppi is the usual choice, and 600 for small originals.

\section{Epson's corrections}\label{sec:corrections}
They come from Epson's driver, the same ones as in Epson Scan, and CedarScan shows only those the scanner offers.
\begin{itemize}
\item \ui{Unsharp mask}: sharpens edges (low, medium, high).
\item \ui{Descreening}: removes the dot pattern of printed pictures (magazines, newspapers); prints only.
\item \ui{Backlight correction}: brightens dark parts of a picture taken against the light. On a dark frame it raised
  the average brightness from 0.31 to 0.59.
\item \ui{Dust removal}: hides dust specks. On the frame we tried, it made no visible difference.
\item \ui{Colour restoration}: brings back the colours of faded prints and slides.
\end{itemize}
For a not-inverted scan you will convert yourself, leave them off: the converter works best on the scan as it is.

\section{Files}
TIFF, PNG or JPEG (JPEG holds 8 bits per channel, so 48-bit and 16-bit scans go to TIFF or PNG). Names are a prefix and a
number, \texttt{roll12\_0001.tif}, \texttt{roll12\_0002.tif}, \ldots, and a number already in the folder is never used
again. A scan can be turned 90\textdegree{} either way or 180\textdegree{}, without losing anything.

\section{Prints and documents}
Choose \ui{Document type: Flatbed}, put the original face down in the corner the scanner marks, press \ui{Preview} and
drag the area you want. 24-bit colour at 300\,ppi suits most prints.

\section{CedarScan's own driver (Perfection V100)}
With a V100 connected, \ui{Driver} under \ui{Document} lets you choose who talks to the scanner: \ui{Epson}, the default,
or \ui{CedarScan (experimental)}, a driver of our own, open source. On film both find the same frames and save the same
tones and colours, within about one level of 255. CedarScan's scans film \emph{not inverted}, slides, prints and documents;
to invert a negative, for black \& white or for the corrections of section~\ref{sec:corrections}, go back to \ui{Epson}. Epson's driver has to be
installed for both, because the scanner takes its firmware from it. On Intel Macs only Epson's is offered for now.

\section{Other Epson scanners}\label{sec:scanners}
CedarScan works with the scanners Epson's ICA Scanner Driver supports: 226 models, 48 with a film unit, among them the
Perfection V200, V30/V300, V33/V330, V350, V37/V370, V500, V550, V600, V700/V750 and V800/V850, the Perfection 1240 to
4990 and the Expression 1600, 1680, 10000XL and 11000XL. The full list, with USB ids, is in \texttt{docs/SCANNERS.md}
in the repository. Only the V100 has been tried. On other models, frame detection may not find frames on holders with
several strips side by side: drag to draw each frame. If you try one, please say how it went in an issue on GitHub.

\section{Command line}
\texttt{cedarscan-cli} does the same from scripts: \texttt{info} (the scanner and what it offers), \texttt{preview},
\texttt{detect} (frames in an image), \texttt{scan} and \texttt{stats}. Its results are JSON. It is built with the app
from the source (\texttt{swift build -c release}).

\section{If something goes wrong}
\begin{description}[style=nextline]
\item[``Your Epson scanner is connected, but Epson's ICA driver is not installed''] Install the driver (section 2) and
  press \ui{Retry}.
\item[``No scanner''] Check the USB cable (through a hub is fine) and that the scanner is on, then \ui{Retry}.
\item[``The scanner is in use by another program''] Close Image Capture, Preview or another CedarScan. If nothing else
  has it, switch the scanner off and on again.
\item[``The scanner was switched off or unplugged''] Switch it on: the window finds it again by itself, and nothing
  half scanned is left in the folder. Scan again.
\item[``At this resolution CedarScan's driver does not take the whole width of the glass''] Choose a lower resolution, draw
  a narrower area, or go back to Epson's driver.
\item[``The scanner is busy''] It is most likely finishing a scan that was stopped: it goes on to the end of its pass
  and is free again by itself in 2--4 minutes. Wait, then press \ui{Retry}.
\item[No frames found] Drag on the preview to draw each frame. Detection has been tried on 35\,mm strips.
\item[macOS will not open CedarScan] See \emph{First launch} in section 2.
\end{description}

\section*{About}
CedarScan is free and open source, by CedarLabs (\url{https://github.com/cedarcreeks/CedarScan}). Its code is under the
MIT licence; the CedarLabs and CedarScan names and symbol, and the example photographs in this manual, are not. It is
not made by or affiliated with Epson; Epson, Epson Scan and Perfection are trademarks of Seiko Epson Corporation.
'''

BODY_ES = r'''
\section{Qué es CedarScan}
CedarScan escanea película y fotos con un escáner Epson en un Mac actual, como hacía Epson Scan. Epson Scan es de 32 bits
y dejó de funcionar después de macOS 10.14; para muchos escáneres Epson (Perfection V100, V200, V300, V500, V700/V750,
4990\ldots) Epson no hizo Epson Scan 2, y sólo queda su driver de \emph{Captura de Imagen} (ICA), que la app Captura de
Imagen de Apple maneja con pocos controles.
CedarScan usa ese mismo driver y le devuelve el flujo de Epson Scan: tipos de documento y de película, detección
automática de fotogramas, 48 bits, todas las resoluciones y las correcciones de Epson.

Hace falta:
\begin{itemize}
\item un Mac con macOS 13 o posterior (hecha en Apple Silicon);
\item un escáner Epson compatible con el driver ICA de Epson: 226 modelos, 48 con unidad de película
  (apartado~\ref{sec:scanners}). De momento se ha probado con el Perfection V100 Photo;
\item el \emph{ICA Scanner Driver} de Epson, gratis.
\end{itemize}

\section{Instalación}
\begin{enumerate}
\item \ui{El driver de Epson.} Descarga \texttt{ESICA\_5.8.23.dmg} de Epson
  (\url{https://ftp.epson.com/drivers/ESICA_5.8.23.dmg}, 33\,MB, el mismo \ui{ICA Scanner Driver} para todos los
  modelos, o desde la página de tu escáner en \url{https://epson.com/Support/sl/s}). Ábrelo y pasa el instalador.
  CedarScan no puede incluirlo: la licencia de Epson no permite redistribuirlo.
\item \ui{CedarScan.} Descarga \texttt{CedarScan.dmg} de
  \url{https://github.com/cedarcreeks/CedarScan/releases/latest}, ábrelo y arrastra \ui{CedarScan} a la carpeta
  \ui{Aplicaciones} que hay al lado. Funciona en Apple Silicon y en Macs Intel, con macOS 13 o posterior.
\item \ui{La primera vez.} CedarScan no está registrada en Apple, así que macOS la para una vez. Elige \ui{OK} (no
  \ui{Trasladar a la Papelera}), abre \ui{Ajustes del Sistema $\rightarrow$ Privacidad y seguridad}, busca \emph{Se ha
  bloqueado «CedarScan»} y pulsa \ui{Abrir igualmente}, otra vez \ui{Abrir igualmente} y tu contraseña. En macOS
  13--14: clic con Control en CedarScan, en Aplicaciones, y \ui{Abrir}. Después se abre como cualquier otra app.
\end{enumerate}

\section{La ventana}
\pic{img/window_preview.png}{0.98}{La ventana tras la vista previa de una tira de negativo color de 35\,mm: los
fotogramas encontrados en la tira, y el primero, grande y en positivo, debajo. La app está en inglés por defecto; el
idioma se cambia abajo.}
\begin{itemize}
\item \ui{A la izquierda, los ajustes}: el original (tipo de documento), el destino (tipo de imagen, resolución), los
  ajustes de Epson y el fichero (carpeta, formato, nombre, giro).
\item \ui{A la derecha, la vista previa}: todo el área del escáner para ese tipo de documento. Cada fotograma encontrado
  lleva un recuadro con una casilla y su número: la casilla lo incluye o lo deja fuera; un clic en el fotograma lo
  enseña debajo, grande y en positivo; arrastrando se dibuja un área propia, y con clic derecho se quita una dibujada.
  Bajo el fotograma grande: las flechas al siguiente y al anterior, \ui{Incluir en el escaneo} y cómo verlo
  (\ui{Positivo}, \ui{B/N} para negativos en blanco y negro, \ui{Tal cual}).
\item \ui{Abajo}: el estado y el nombre del escáner, los mensajes, el idioma (English o Español) y los botones
  \ui{Vista previa} y \ui{Escanear}. Mientras escanea, \ui{Escanear} pasa a \ui{Cancelar}.
\end{itemize}
Un escáner sólo lo puede usar un programa a la vez: cierra antes Captura de Imagen, Vista Previa u otro CedarScan.

\section{Escanear película, paso a paso}
\begin{enumerate}
\item Pon la película en su soporte, con la emulsión hacia abajo, y el soporte en el cristal como indica la guía de tu
  escáner. En el V100 la luz está en la tapa: saca de la tapa la plancha blanca de documentos antes de escanear película.
\item En \ui{Tipo de documento}, elige qué es: \ui{Película positiva} (diapositivas), \ui{Negativo color},
  \ui{Negativo B/N} o \ui{Película sin invertir} (apartado~\ref{sec:modes}).
\item Elige el \ui{Tipo de imagen} y la \ui{Resolución} (apartado~\ref{sec:resolution}).
\item Pulsa \ui{Vista previa}. En el V100, la del área de película tarda unos 45 segundos. CedarScan encuentra los
  fotogramas de una tira de 35\,mm y selecciona los que tienen imagen. Con \ui{Recorte} en \ui{Fotograma entero, con
  borde} (el de serie) cada fotograma va del hueco anterior al siguiente y no se corta nada de la imagen: las cámaras
  exponen algo más de 36 $\times$ 24\,mm, y el borde lo recortas después. \ui{36 $\times$ 24 mm} da el fotograma
  nominal, con el margen que elijas.
\item Revisa los fotogramas. Haz clic en uno para verlo grande y en positivo bajo la tira: una conversión rápida de la
  vista previa, para elegir (las flechas del teclado pasan al siguiente y al anterior). Su casilla, arriba a la izquierda
  del fotograma en la tira, o \ui{Incluir en el escaneo} lo dejan fuera o lo vuelven a meter. Arrastra sobre la tira para
  dibujar un área que la detección no vio.
\item Pulsa \ui{Escanear}. Cada fotograma seleccionado da un fichero en la carpeta, numerado para no pisar nunca un
  escaneo anterior. En el V100, un fotograma a 600\,ppp y 48 bits tardó 24 segundos. \ui{Mostrar en el Finder} abre la
  carpeta.
\end{enumerate}

\section{Qué modo de película}\label{sec:modes}
Para el negativo color hay dos caminos, y las imágenes de abajo son el mismo fotograma por los dos.
\begin{itemize}
\item \ui{Negativo color}: el driver de Epson invierte la película y quita la máscara naranja. Sale una imagen acabada
  al momento, con las decisiones de color de Epson.
\item \ui{Película sin invertir}: la luz que atravesó la película, tal cual: naranja y plana. No se decide nada por ti,
  así que la conviertes tú, fotograma a fotograma o el carrete entero, en un conversor de negativos (CedarLabs, Negative
  Lab Pro, darktable\ldots). Elige color de 48 bits: la conversión estira los tonos, y con 8 bits se verían escalones.
\end{itemize}
\pic{img/strip_raw.jpg}{0.98}{Una tira de negativo color de 35\,mm, escaneada sin invertir (vista previa).}
\begin{figure}[H]\centering
\includegraphics[width=0.32\linewidth]{img/frame_raw.jpg}\hfill
\includegraphics[width=0.32\linewidth]{img/frame_epson_negative.jpg}\hfill
\includegraphics[width=0.32\linewidth]{img/frame_cedarlabs.jpg}\par
\small\color{darkgray}Un fotograma a 600\,ppp: sin invertir (izquierda), \ui{Negativo color} del driver de Epson
(centro), y el escaneo sin invertir convertido en CedarLabs, medido sobre la tira (derecha).
\end{figure}
El \ui{Negativo B/N} lo invierte el driver y se escanea en grises. La \ui{Película positiva} (diapositivas) se escanea
tal cual.

\section{Resolución}\label{sec:resolution}
El driver acepta muchas resoluciones (en el V100, 19 entre 50 y 4800\,ppp, y al escanear cualquier valor entre 50 y
9600). El selector ofrece en cambio una escalera corta, cada paso con los megapíxeles de un fotograma de 35\,mm: 300,
600, 1200, 2400 y 3200\,ppp en película (desde 150 para fotos y documentos). La resolución óptica del V100 es
3200\,ppp; los pasos por encima van aparte, como en Epson Scan, marcados como \emph{interpolados}: 4800, 6400 y
9600\,ppp, que escanea el propio driver, y 12800\,ppp, un escaneo a 3200 ampliado cuatro veces (Lanczos). Añaden más
píxeles que detalle.

\begin{center}
\begin{tabular}{rrrrl}
\toprule
ppp & píxeles de un fotograma de 35\,mm & megapíxeles & TIFF de 48 bits & para\\
\midrule
300 & 425 $\times$ 283 & 0,1 & 0,7\,MB & hojas de contactos\\
600 & 850 $\times$ 567 & 0,5 & 3\,MB & pantalla, pruebas\\
1200 & 1701 $\times$ 1134 & 1,9 & 11\,MB & web, copias pequeñas\\
2400 & 3402 $\times$ 2268 & 7,7 & 44\,MB & copias hasta A4, más o menos\\
3200 & 4535 $\times$ 3024 & 13,7 & 78\,MB & todo el detalle que ve el V100\\
4800 & 6803 $\times$ 4535 & 30,9 & 177\,MB & interpolada por el driver\\
6400 & 9071 $\times$ 6047 & 54,9 & 314\,MB & interpolada por el driver\\
9600 & 13606 $\times$ 9071 & 123,4 & 706\,MB & interpolada por el driver\\
12800 & 18142 $\times$ 12094 & 219,4 & 1,2\,GB & interpolada (ampliada)\\
\bottomrule
\end{tabular}
\end{center}
Para fotos y documentos en el cristal, lo habitual es 300\,ppp, y 600 para originales pequeños.

\section{Las correcciones de Epson}\label{sec:corrections}
Vienen del driver de Epson, las mismas que en Epson Scan, y CedarScan sólo enseña las que ofrece el escáner.
\begin{itemize}
\item \ui{Máscara de enfoque}: realza los bordes (baja, media, alta).
\item \ui{Destramado}: quita la trama de puntos de las imágenes impresas (revistas, periódicos); sólo en el cristal.
\item \ui{Corrección de contraluz}: aclara las zonas oscuras de una foto a contraluz. En un fotograma oscuro subió el
  brillo medio de 0,31 a 0,59.
\item \ui{Eliminación de polvo}: disimula las motas de polvo. En el fotograma probado no se notó diferencia.
\item \ui{Restauración del color}: recupera los colores de fotos y diapositivas desvaídas.
\end{itemize}
En un escaneo sin invertir que vas a convertir tú, déjalas apagadas: el conversor trabaja mejor con el escaneo tal cual.

\section{Ficheros}
TIFF, PNG o JPEG (el JPEG guarda 8 bits por canal, así que los escaneos de 48 y 16 bits van a TIFF o PNG). Los nombres
son un prefijo y un número, \texttt{roll12\_0001.tif}, \texttt{roll12\_0002.tif}\ldots, y un número que ya está en la
carpeta nunca se repite. Un escaneo se puede girar 90\textdegree{} a cualquier lado o 180\textdegree{}, sin perder nada.

\section{Fotos y documentos}
Elige \ui{Tipo de documento: Cristal}, pon el original boca abajo en la esquina que marca el escáner, pulsa
\ui{Vista previa} y arrastra el área que quieras. Color de 24 bits a 300\,ppp vale para casi todas las fotos.

\section{El driver propio de CedarScan (Perfection V100)}
Con un V100 conectado, \ui{Driver}, debajo de \ui{Documento}, elige quién habla con el escáner: \ui{Epson}, el de serie, o
\ui{CedarScan (experimental)}, un driver nuestro y de código abierto. En película los dos encuentran los mismos fotogramas y
guardan los mismos tonos y colores, con una diferencia de más o menos un nivel de 255. El de CedarScan escanea película \emph{sin invertir},
diapositivas, fotos y documentos; para invertir un negativo, para blanco y negro o para las correcciones del apartado~\ref{sec:corrections},
vuelve a \ui{Epson}. El driver de Epson tiene que estar instalado para los dos, porque de él sale el firmware del
escáner. En los Mac Intel, de momento sólo se ofrece el de Epson.

\section{Otros escáneres Epson}\label{sec:scanners}
CedarScan sirve para los escáneres del driver ICA de Epson: 226 modelos, 48 con unidad de película, entre ellos los
Perfection V200, V30/V300, V33/V330, V350, V37/V370, V500, V550, V600, V700/V750 y V800/V850, los Perfection del 1240 al
4990 y los Expression 1600, 1680, 10000XL y 11000XL. La lista entera, con sus identificadores USB, está en
\texttt{docs/SCANNERS.md} del repositorio. Sólo se ha probado el V100. En otros modelos la detección puede no encontrar
los fotogramas en soportes con varias tiras juntas: arrastra para dibujar cada uno. Si pruebas uno, cuéntalo en una
incidencia en GitHub.

\section{Línea de órdenes}
\texttt{cedarscan-cli} hace lo mismo desde guiones: \texttt{info} (el escáner y lo que ofrece), \texttt{preview},
\texttt{detect} (fotogramas en una imagen), \texttt{scan} y \texttt{stats}. Sus resultados salen en JSON. Se compila con
la app desde el código (\texttt{swift build -c release}).

\section{Si algo falla}
\begin{description}[style=nextline]
\item[«Tu escáner Epson está conectado, pero falta el driver ICA de Epson»] Instala el driver (apartado 2) y pulsa
  \ui{Reintentar}.
\item[«No hay escáner»] Comprueba el cable USB (por un concentrador vale) y que el escáner esté encendido; después,
  \ui{Reintentar}.
\item[«Otro programa está usando el escáner»] Cierra Captura de Imagen, Vista Previa u otro CedarScan. Si no lo tiene
  nadie, apaga y enciende el escáner.
\item[«El escáner se ha apagado o desconectado»] Enciéndelo: la ventana lo encuentra sola, y en la carpeta no queda nada
  a medias. Vuelve a escanear.
\item[«A esta resolución el driver de CedarScan no abarca todo el ancho del cristal»] Elige una menor, dibuja una zona más
  estrecha o vuelve al driver de Epson.
\item[«El escáner está ocupado»] Suele estar terminando un escaneo que se paró: sigue hasta el final de su pasada y se
  libera solo en 2--4 minutos. Espera y pulsa \ui{Reintentar}.
\item[No encuentra fotogramas] Arrastra sobre la vista previa para dibujar cada uno. La detección está probada con tiras
  de 35\,mm.
\item[macOS no deja abrir CedarScan] Mira \emph{La primera vez} en el apartado 2.
\end{description}

\section*{Acerca de}
CedarScan es libre y gratuita, de CedarLabs (\url{https://github.com/cedarcreeks/CedarScan}). Su código tiene licencia
MIT; el nombre y el símbolo de CedarLabs y de CedarScan, y las fotos de ejemplo de este manual, no. No es de Epson ni
está afiliada a Epson; Epson, Epson Scan y Perfection son marcas de Seiko Epson Corporation.
'''

TEXTS = {
    "en": dict(babel="english", by="by CedarLabs", subtitle="Epson Scan for a modern Mac", manual="Manual",
               version_word="version",
               legal=r"Example photographs \copyright{} cedarcreeks, all rights reserved. Not made by or affiliated with Epson.",
               body=BODY_EN),
    "es": dict(babel="spanish,es-noquoting", by="de CedarLabs", subtitle="Epson Scan para un Mac actual", manual="Manual",
               version_word="versión",
               legal=r"Fotos de ejemplo \copyright{} cedarcreeks, todos los derechos reservados. No es de Epson ni está afiliada a Epson.",
               body=BODY_ES),
}


if __name__ == "__main__":
    for lang in ("en", "es"):
        build(lang, HERE)
