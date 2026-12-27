"""Build a standalone x64 WPF installer using Windows' .NET Framework compiler."""
import argparse
import os
from pathlib import Path
import re
import struct
import subprocess
import tempfile
from xml.etree import ElementTree

HERE = Path(__file__).resolve().parent
LOGO = HERE.parents[1] / "Mojo/utils/jupyter-mojo/kernel"
FX = Path(os.environ["SystemRoot"]) / "Microsoft.NET/Framework64/v4.0.30319"


def build(msi: Path, version: str, preview=False):
    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        raise ValueError(version)
    output = msi.with_name("Preview.exe" if preview else "MojoSetup.exe")
    with tempfile.TemporaryDirectory(dir=msi.parent) as temp:
        work = Path(temp)
        svg = ElementTree.fromstring((LOGO / "logo.svg").read_bytes().lstrip())
        colors = dict(re.findall(r"\.(st\d+)\{fill:(#\w+);", svg.find("{*}style").text))
        canvas = ElementTree.Element("Canvas", xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation")
        for path in svg.iterfind(".//{*}path"):
            ElementTree.SubElement(canvas, "Path", Fill=colors[path.get("class")], Data=path.get("d"))
        ElementTree.ElementTree(canvas).write(work / "Flame.xaml")
        png = (LOGO / "logo-64x64.png").read_bytes()
        (work / "mojo.ico").write_bytes(struct.pack("<HHHBBBBHHII", 0, 1, 1, 64, 64, 0, 0, 1, 32, len(png), 22) + png)
        (work / "Version.cs").write_text(f'[assembly:System.Reflection.AssemblyVersion("{version}.0")]')
        subprocess.run([
            FX / "csc.exe", "/nologo", "/codepage:65001", "/platform:x64", "/optimize+",
            "/target:exe" if preview else "/target:winexe", "/out:" + output.name,
            "/define:PREVIEW" if preview else "/define:RELEASE", "/win32icon:mojo.ico",
            "/lib:" + str(FX / "WPF"), "/reference:WindowsBase.dll,PresentationCore.dll,PresentationFramework.dll,System.Xaml.dll,System.Windows.Forms.dll",
            "/resource:" + str(HERE / "Setup.xaml") + ",Setup.xaml", "/resource:Flame.xaml",
            "/resource:" + str(msi.resolve()) + ",package.msi",
            "Version.cs", HERE / "Setup.cs", HERE / "Installer.cs",
        ], cwd=work, check=True)
        (work / output.name).replace(output)
    if preview:
        subprocess.run([output.resolve()], cwd=output.parent, check=True, timeout=15)
    return output


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("msi", type=Path)
    parser.add_argument("version")
    parser.add_argument("--preview", action="store_true")
    args = parser.parse_args()
    print(build(args.msi, args.version, args.preview))

