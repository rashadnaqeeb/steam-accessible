-- Steam Accessible: Dock icon / login item = "show"; steam:// links arrive via open location.
on run
	do shell script quoted form of POSIX path of (path to resource "steam-a11y.sh") & " show"
end run

on open location theURL
	do shell script quoted form of POSIX path of (path to resource "steam-a11y.sh") & " " & quoted form of theURL
end open location

