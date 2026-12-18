; hello_client.au3 -- the program printed in chapter 03 of WebSocket_Quick_Start.pdf.
; Author : Numeric1 -- Licence : MIT
#include "..\WebSocket.au3"

If Not _WS_Startup() Then Exit 1

Local $h = _WS_Connect("ws://127.0.0.1:8181/chat")
If $h < 0 Then
    ConsoleWrite("step " & @error & "/" & @extended & " :: " & _WS_ErrorText(-1) & @CRLF)
    ConsoleWrite("addresses: " & _WS_LastWalk() & @CRLF)
    _WS_Cleanup()
    Exit 1
EndIf

Local $b = _WS_Call($h, "hello", 8000)
If @error Then
    ConsoleWrite("round trip failed: " & _WS_ErrorText($h) & @CRLF)
Else
    ConsoleWrite("answer: " & BinaryToString($b, 8) & @CRLF)
EndIf

_WS_Close($h, 1000, "done", 2000)
_WS_Cleanup()
