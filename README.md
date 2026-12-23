# xampp-doctor

Diagnostica y repara XAMPP en Windows con un doble clic. Pensado para las aulas de informática, donde XAMPP falla a menudo (MySQL que no arranca, puertos ocupados, phpMyAdmin que no conecta…) y no hay tiempo de arreglarlo a mano PC por PC.

**[Descargar el ZIP](https://github.com/espi0207/xampp-doctor/releases/latest/download/xampp-doctor.zip)**, descomprimirlo en un pen y listo: lo ejecutas en el PC que falla y deja un informe en la carpeta `informes`.

## Cómo se usa

| Archivo | Qué hace |
|---|---|
| `1-DIAGNOSTICO.bat` | Revisa todo XAMPP **sin cambiar nada** y deja un informe. |
| `2-REPARAR.bat` | Hace el mismo diagnóstico, arregla lo que tenga arreglo (guardando copias antes) y vuelve a comprobarlo todo. Repite hasta 3 pasadas y acaba con **TODO BIEN** (verde) o **QUEDA ALGO** (rojo). |
| `3-DESHACER.bat` | Devuelve la configuración a como estaba antes de una reparación (por defecto, la última). |

Los tres piden permiso de administrador.

`2-REPARAR` no se para a preguntar salvo en dos casos: antes de instalar Visual C++ (lo descarga de microsoft.com) y antes de crear una carpeta de datos de MySQL vacía. Las bases de datos y las webs de los alumnos nunca se borran.

Si XAMPP no está en `<unidad>:\xampp`, desde PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File herramientas\xampp-doctor.ps1 -Modo diagnostico -Xampp "D:\ruta\xampp"
```

Para no arrancar Apache ni MySQL de prueba, añade `-SinArranque`.

## Qué revisa

1. **Equipo**: espacio en disco, carpeta de XAMPP movida de sitio, permisos, archivos de solo lectura.
2. **Otros XAMPP**: busca todos los del equipo. Si hay uno en `C:` (congelada en muchas aulas) y otro en `D:`, para el de `C:`, hace copia de seguridad de sus webs y bases y pasa al de `D:` solo lo que no exista.
3. **Visual C++**: sin él no arrancan Apache ni PHP.
4. **Apache**: configuración (`httpd -t`), puertos 80/443 ocupados (IIS, Skype, VMware…), servicios rotos, `htdocs`, log de errores. Si hay un error en la configuración, desactiva solo esa línea o ese bloque.
5. **PHP**: `php.ini`, `extension_dir`, extensiones (mysqli, pdo_mysql, mbstring, openssl), carpetas de sesiones y subidas. Avisa si esa versión de PHP tiene el fallo PHP2Shell (CVE-2026-109618).
6. **MySQL / MariaDB**: `my.ini`, carpeta `data`, puerto 3306 ocupado por otro MySQL, réplica estropeada (`multi-master.info`), servicios duplicados. Prueba a arrancarlo y lee el error: InnoDB o Aria dañados, tablas de usuarios dañadas, falta `root@localhost`, permisos, disco lleno.
7. **phpMyAdmin**: que el puerto y la contraseña coincidan con MySQL; abre la página y mira si da error.
8. **Panel de XAMPP**: los puertos que vigila (lo cierra y lo vuelve a abrir, porque solo lee los puertos al abrirse).
9. **localhost**, otros servidores instalados y cuelgues en el Visor de eventos.

## Seguridad

- Antes de cambiar un archivo guarda una copia en `<xampp>\_copias_reparacion\<fecha>\`. `3-DESHACER` usa esas copias.
- Antes de tocar los datos de MySQL copia la carpeta entera en `<xampp>\mysql\data_copia_<fecha>`.
- Los usuarios de MySQL creados a mano no se pierden: si sus tablas se rompen, primero las rehace el propio MySQL y, si hay que reponer las de fábrica, los guarda antes y los vuelve a poner.
- `3-DESHACER` solo devuelve archivos de XAMPP y el `hosts` de Windows, aunque en la carpeta de copias haya otra cosa.
- Como pide permiso de administrador y prueba a arrancar el Apache, el PHP y el MySQL de esa carpeta, úsalo en equipos de los que te fíes: si alguien ha cambiado esos programas por otros, los estarías ejecutando con todos los permisos.
- No para ni cambia otros programas (IIS, otro MySQL…): si ocupan un puerto, mueve XAMPP a otro libre y avisa de cuál.

## Pruebas

En cada cambio, GitHub prueba en Windows las piezas que leen y cambian la configuración (puertos, `my.ini`, phpMyAdmin, rutas y copias) sobre un XAMPP de mentira. Para lanzarlas en tu equipo, con Pester 5:

```powershell
Invoke-Pester pruebas -Output Detailed
```

La reparación completa se probó a mano, estropeando XAMPP a propósito en una máquina virtual.

## Requisitos

- Windows 10 u 11 con Windows PowerShell 5.1 (viene de serie).
- XAMPP (probado con la 8.2.12).

## Licencia

MIT
