; hello_server.au3 -- the program printed in chapter 04 of WebSocket_Quick_Start.pdf.
; Author : Numeric1 -- Licence : MIT
#include "..\WebSocket.au3"

If Not _WS_Startup() Then Exit 1
Local $hl = _WS_Listen(8181)                       ; 127.0.0.1, plain ws://
If $hl < 0 Then
    ConsoleWrite("cannot listen: " & _WS_ErrorText(-1) & @CRLF)
    _WS_Cleanup()
    Exit 1
EndIf
ConsoleWrite("listening on " & _WS_ListenPort($hl) & @CRLF)

While 1
    Local $h = _WS_Accept($hl)                     ; -1 = nobody is dialing now
    If $h < 0 Then
        Sleep(10)                                  ; _WS_Accept never waits, so the loop must
        ContinueLoop
    EndIf
    If _WS_UpgradeHead($h, 4000) < 0 Then          ; the request head first
        _WS_CloseRefused($h, "400 Bad Request", 2000)
        ContinueLoop
    EndIf
    ConsoleWrite("path=" & _WS_Path($h) & " origin=" & _WS_RequestHeader($h, "Origin") & @CRLF)
    If _WS_UpgradeAnswer($h, "", "", 4000) < 0 Then    ; accept, no subprotocol
        _WS_CloseHandle($h)
        ContinueLoop
    EndIf
    Local $b = _WS_WaitMessage($h, 8000)
    If @error = 0 Then _WS_Send($h, BinaryToString($b, 8))
    _WS_Flush($h, 3000)
    _WS_Close($h, 1000, "", 2000)
WEnd
; a real exit path also calls _WS_CloseListener($hl) and _WS_Cleanup()
