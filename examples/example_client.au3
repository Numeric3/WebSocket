; =============================================================================
; example_client.au3 -- a minimal client built only on the layer 4 API.
;
; Everything the client does goes through _WS_* : _WS_Startup, _WS_Connect,
; _WS_Call, _WS_Send, _WS_Flush, _WS_Pump, _WS_WaitMessage, _WS_Close,
; _WS_Cleanup. Nothing here touches Winsock, Schannel or websocket.dll directly:
; that is the promise of the layering, and this file is what proves it.
;
; Usage : example_client.au3 [url] [ignoreSelfSigned]
;           url                default ws://127.0.0.1:8765/chat
;           ignoreSelfSigned   "1" to accept a self-signed certificate chain on
;                              wss://. It does NOT weaken the name check (V6): the
;                              host in the URL must still match the certificate.
;
; Run it against example_server.au3, from this folder:
;           ws  : AutoIt3.exe example_client.au3 ws://127.0.0.1:8765/chat
;           wss : AutoIt3.exe example_client.au3 wss://localhost:8765/chat 1
; The port is whatever the server printed. Every step below prints elapsed
; milliseconds, so a slow leg is visible instead of guessed at.
;
; Author : Numeric1 -- Licence : MIT (see the LICENSE file next to ws.au3)
; =============================================================================

#include "..\WebSocket.au3"

Global $g_sUrl = ($CmdLine[0] >= 1 ? $CmdLine[1] : "ws://127.0.0.1:8765/chat")
Global $g_fIgnoreRoot = ($CmdLine[0] >= 2 ? ($CmdLine[2] = "1" ? True : False) : False)

If Not _WS_Startup() Then
    ConsoleWrite("layer 4 unavailable: websocket.dll missing or Winsock refused to start" & @CRLF)
    Exit 1
EndIf

; --- open -------------------------------------------------------------------
; The offered subprotocols are part of the request head; the server picks one and
; _WS_SelectedSub tells us WHICH one it kept (empty = it answered without any).
Local $t0 = TimerInit()
Local $h = _WS_Connect($g_sUrl, 15000, "chat,superchat", 65536, 4194304, $g_fIgnoreRoot)
If $h < 0 Then
    ConsoleWrite("connect step " & @error & "/" & @extended & " :: " & _WS_ErrorText(-1) & @CRLF)
    ConsoleWrite("addresses tried: " & _WS_LastWalk() & @CRLF)
    _WS_Cleanup()
    Exit 2
EndIf
; @extended must be read BEFORE anything else runs: TimerDiff overwrites it, and a
; lost @extended is how an example ends up printing a number that never was true.
Local $iTried = @extended
Local $iOpenMs = TimerDiff($t0)
ConsoleWrite("open " & $g_sUrl & " in " & $iOpenMs & " ms (addresses raced: " & $iTried & ")" & @CRLF)
ConsoleWrite("connection :: " & _WS_Info($h) & @CRLF)

; --- three round trips, each one call ---------------------------------------
; _WS_Call arms the frame, serves the send queue and waits for the answer. It is
; the blocking convenience on top of _WS_Request + _WS_WaitMessage; a program with
; its own loop uses those two instead, plus _WS_Pump.
Local $aText = "hello over the wire"
Local $bBin = Binary("0x000102FEFF616263")
Local $sBig = ""
For $i = 1 To 20000
    $sBig &= "0123456789"
Next
; 200 000 bytes is far above the 65536 armed receive buffer, so it arrives as
; fragments and layer 3 reassembles them before _WS_Call answers (measure A4).

Local $iOk = 0, $iFail = 0

; 1. text: the answer must come back as a text frame.
Local $b = _WS_Call($h, $aText, 8000)
Local $e = @error, $t = @extended
If $e = 0 Then
    If $t = $Wsp_UTF8_MESSAGE And BinaryToString($b, 8) = $aText Then
        $iOk += 1
        ConsoleWrite("text  echo ok  " & StringLen($aText) & " bytes" & @CRLF)
    Else
        $iFail += 1
        ConsoleWrite("text  echo MISMATCH type=0x" & Hex($t) & " len=" & BinaryLen($b) & @CRLF)
    EndIf
Else
    $iFail += 1
    ConsoleWrite("text  step " & $e & "/" & $t & " :: " & _WS_ErrorText($h) & @CRLF)
EndIf

; 2. binary: the frame type must survive the round trip, not degrade to text.
$b = _WS_Call($h, $bBin, 8000)
$e = @error
$t = @extended
If $e = 0 Then
    If $t = $Wsp_BINARY_MESSAGE And $b = $bBin Then
        $iOk += 1
        ConsoleWrite("binary echo ok  " & BinaryLen($bBin) & " bytes" & @CRLF)
    Else
        $iFail += 1
        ConsoleWrite("binary echo MISMATCH type=0x" & Hex($t) & " len=" & BinaryLen($b) & @CRLF)
    EndIf
Else
    $iFail += 1
    ConsoleWrite("binary step " & $e & "/" & $t & " :: " & _WS_ErrorText($h) & @CRLF)
EndIf

; 3. large text: fragmentation and reassembly, timed.
$t0 = TimerInit()
$b = _WS_Call($h, $sBig, 20000)
$e = @error
$t = @extended
Local $iBigMs = TimerDiff($t0)
If $e = 0 Then
    If $t = $Wsp_UTF8_MESSAGE And BinaryLen($b) = StringLen($sBig) Then
        $iOk += 1
        ConsoleWrite("large echo ok  " & BinaryLen($b) & " bytes in " & $iBigMs & " ms" & @CRLF)
    Else
        $iFail += 1
        ConsoleWrite("large MISMATCH type=0x" & Hex($t) & " len=" & BinaryLen($b) & " in " & $iBigMs & " ms" & @CRLF)
    EndIf
Else
    $iFail += 1
    ConsoleWrite("large step " & $e & "/" & $t & " in " & $iBigMs & " ms :: " & _WS_ErrorText($h) & @CRLF)
EndIf

; --- arm two frames without waiting, then flush once -------------------------
; _WS_Send only arms: the bytes leave when the send queue is served. Two armed
; frames at once are legal (the old "one armed send only" rule measured FALSE), so
; a batch costs one flush instead of one round trip per message.
Local $sMark = "batch-"
For $i = 1 To 3
    _WS_Send($h, $sMark & $i)
    If @error Then
        $iFail += 1
        ConsoleWrite("arm refused at " & $i & " step " & @error & "/" & @extended & @CRLF)
        ExitLoop
    EndIf
Next
Local $iFrames = _WS_Flush($h, 5000)
Local $eFlush = @error
ConsoleWrite("flush returned " & $iFrames & " completed frames, @error " & $eFlush & @CRLF)
If $eFlush <> 0 Then $iFail += 1

; Drain the three echoes. _WS_Pump delivers them - one tick can hand over more than
; one message - and _WS_WaitMessage pulls them out of the delivery queue in order.
Local $iSeen = 0
For $iRound = 1 To 12
    _WS_Pump($h, 20)
    While 1
        Local $bMsg = _WS_WaitMessage($h, 0)
        Local $eMsg = @error
        Local $iType = @extended
        If $eMsg = 1 Then ExitLoop ; nothing waiting, this slice is over
        If $eMsg = 3 Or $iType = $Wsp_CLOSE_BUFFER Then
            ConsoleWrite("server closed the connection :: " & _WS_CloseInfo($h) & @CRLF)
            $iSeen = -1
            ExitLoop 2
        EndIf
        If $eMsg <> 0 Then
            ConsoleWrite("receive error step " & $eMsg & "/" & $iType & @CRLF)
            $iSeen = -1
            ExitLoop 2
        EndIf
        If $iType = $Wsp_UTF8_MESSAGE And StringLeft(BinaryToString($bMsg, 8), 6) = $sMark Then $iSeen += 1
    WEnd
    If $iSeen = 3 Then ExitLoop
    Sleep(10)
Next
If $iSeen = 3 Then
    $iOk += 1
    ConsoleWrite("batch ok  3 frames armed, 3 echoes dequeued" & @CRLF)
Else
    $iFail += 1
    ConsoleWrite("batch incomplete :: " & $iSeen & " of 3 echoes" & @CRLF)
EndIf

; --- close ------------------------------------------------------------------
; 1000 = "normal closure". The UDF writes the close frame, drains the send queue
; and absorbs the peer's own close, so nothing is left dangling in layer 3.
_WS_Close($h, 1000, "client done", 2000)
ConsoleWrite("close @error " & @error & "/" & @extended & @CRLF)

ConsoleWrite("RESULT ok=" & $iOk & " fail=" & $iFail & @CRLF)
_WS_Cleanup()
Exit($iFail = 0 ? 0 : 1)
