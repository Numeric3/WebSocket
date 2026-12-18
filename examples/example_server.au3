; =============================================================================
; example_server.au3 -- a minimal echo server built only on the layer 4 API.
;
; Everything the server does goes through _WS_* : _WS_Listen, _WS_Accept,
; _WS_UpgradeHead, _WS_UpgradeAnswer, _WS_Pump, _WS_WaitMessage, _WS_Send,
; _WS_Close. The routing policy (which path needs which Origin) lives HERE, in
; the caller, which is why the upgrade is split in two calls: the request head is
; read first, the answer is written once the route is known.
;
; One slice per connection per turn: the only blocking leg is the head read, and
; its cost is printed, not hidden.
;
; Usage : example_server.au3 [port] [pfx] [pass] [seconds]
;           port    - local port to bind, default 8765 (0 = let Windows pick)
;           pfx     - PKCS#12 file with the server certificate; WITHOUT it the
;                     server listens plain ws://, WITH it it serves wss://
;           pass    - password of that file, default "autoit"
;           seconds - how long the server stays up, default 60
;
; Run it from this folder, then point example_client.au3 at the printed port:
;           ws  : AutoIt3.exe example_server.au3 8765
;           wss : AutoIt3.exe example_server.au3 8765 ..\..\spike4\srv.pfx autoit 300
; A browser can open the ws:// form directly; the wss:// form needs a certificate
; the browser trusts, which the local test certificate is not.
;
; Author : Numeric1 -- Licence : MIT (see the LICENSE file next to ws.au3)
; =============================================================================

#include "..\WebSocket.au3"

Global $g_iPort = ($CmdLine[0] >= 1 ? Number($CmdLine[1]) : 8765)
Global $g_sPfx = ($CmdLine[0] >= 2 ? $CmdLine[2] : "")
Global $g_sPass = ($CmdLine[0] >= 3 ? $CmdLine[3] : "autoit")
Global $g_iSeconds = ($CmdLine[0] >= 4 ? Number($CmdLine[4]) : 60)

; A slot serves one connection; the index is recycled, so the bookkeeping below is
; sized by the ceiling of layer 3, not by the number of clients.
Global Const $g_iCap = $g_iWspSlots
Global $g_aState[$g_iCap], $g_aHandle[$g_iCap]
For $i = 0 To $g_iCap - 1
    $g_aState[$i] = 0 ; 0 free, 1 head not read yet, 2 open
    $g_aHandle[$i] = -1
Next

If Not _WS_Startup() Then
    ConsoleWrite("layer 4 unavailable: websocket.dll missing or Winsock refused to start" & @CRLF)
    Exit 1
EndIf

; 0 as port lets Windows pick a free one, which is what the paired examples use
; so that two runs on the same machine never collide.
Local $hListen = _WS_Listen($g_iPort, "127.0.0.1", $g_sPfx, $g_sPass)
If $hListen < 0 Then
    ConsoleWrite("cannot listen step " & @error & "/" & @extended & " :: " & _WS_ErrorText(-1) & @CRLF)
    _WS_Cleanup()
    Exit 2
EndIf
Local $iBound = _WS_ListenPort($hListen)
ConsoleWrite("listening " & ($g_sPfx <> "" ? "wss" : "ws") & "://127.0.0.1:" & $iBound & _
        " for " & $g_iSeconds & " s" & @CRLF)
ConsoleWrite("listener :: " & _WS_ListenInfo($hListen) & @CRLF)

Local $tStart = TimerInit(), $iEvents = 0
While TimerDiff($tStart) < $g_iSeconds * 1000
    $iEvents = 0

    ; --- at most one new connection per turn ---------------------------------
    Local $h = _WS_Accept($hListen)
    Local $e = @error
    If $e = 0 Then
        Local $iFree = -1
        For $i = 0 To $g_iCap - 1
            If $g_aState[$i] = 0 Then
                $iFree = $i
                ExitLoop
            EndIf
        Next
        If $iFree < 0 Then
            ; No room: release the handle, the transport is already closed.
            ConsoleWrite("no slot, connection released" & @CRLF)
            _WS_CloseHandle($h)
        Else
            $g_aState[$iFree] = 1
            $g_aHandle[$iFree] = $h
            ConsoleWrite("accepted handle=" & $h & " peer=" & _WS_PeerAddress($h) & @CRLF)
        EndIf
        $iEvents += 1
    ElseIf $e <> 2 Then
        ConsoleWrite("accept error step " & $e & "/" & @extended & @CRLF)
    EndIf

    ; --- every connection advances by ONE slice ------------------------------
    For $i = 0 To $g_iCap - 1
        Local $hh = $g_aHandle[$i]
        If $g_aState[$i] = 1 Then
            ; Leg 1: read the request head. This is the only blocking leg, and
            ; the budget bounds it. @error 5 = method other than GET, already
            ; answered with 405 by the UDF.
            _WS_UpgradeHead($hh, 4000)
            Local $eHead = @error
            $iEvents += 1
            If $eHead Then
                ConsoleWrite("head refused handle=" & $hh & " step " & $eHead & "/" & _
                        @extended & " :: " & _WS_ErrorText($hh) & @CRLF)
                _WS_CloseHandle($hh)
                $g_aState[$i] = 0
                $g_aHandle[$i] = -1
                ContinueLoop
            EndIf

            ; Leg 2: the policy, with the head in hand, then the 101.
            Local $sPath = _WS_Path($hh)
            Local $sAllow = ($sPath = "/private" ? "http://localhost" : "*")
            Local $sSubs = ($sPath = "/chat" ? "chat,superchat" : "")
            _WS_UpgradeAnswer($hh, $sSubs, $sAllow, 4000)
            Local $eAns = @error
            If $eAns Then
                ConsoleWrite("answer refused handle=" & $hh & " step " & $eAns & "/" & _
                        @extended & " :: " & _WS_ErrorText($hh) & @CRLF)
                _WS_CloseHandle($hh)
                $g_aState[$i] = 0
                $g_aHandle[$i] = -1
                ContinueLoop
            EndIf
            $g_aState[$i] = 2
            ConsoleWrite("upgraded handle=" & $hh & " path=[" & $sPath & "] secure=" & _
                    _WS_IsSecure($hh) & " selected=[" & _WS_SelectedSub($hh) & "]" & @CRLF)

        ElseIf $g_aState[$i] = 2 Then
            _WS_Pump($hh, 30)
            Local $ePump = @error
            $iEvents += 1
            While 1
                Local $b = _WS_WaitMessage($hh, 0)
                Local $eMsg = @error, $iType = @extended
                If $eMsg = 1 Then ExitLoop ; nothing waiting: this slice is over
                If $eMsg = 3 Or $iType = $Wsp_CLOSE_BUFFER Then
                    ; Rule V28: a close arrives either as @error 3 or as the TYPE of a
                    ; delivery, and layer 3 has ALREADY answered it. Write nothing.
                    ConsoleWrite("closed by peer handle=" & $hh & " :: " & _WS_CloseInfo($hh) & @CRLF)
                    _WS_CloseHandle($hh)
                    $g_aState[$i] = 0
                    $g_aHandle[$i] = -1
                    ExitLoop
                EndIf
                If $eMsg = 4 Then
                    ConsoleWrite("peer gone handle=" & $hh & @CRLF)
                    _WS_CloseHandle($hh)
                    $g_aState[$i] = 0
                    $g_aHandle[$i] = -1
                    ExitLoop
                EndIf
                If $eMsg <> 0 Then
                    ConsoleWrite("receive error handle=" & $hh & " step " & $eMsg & "/" & $iType & @CRLF)
                    _WS_Close($hh, 1011, "", 1000)
                    $g_aState[$i] = 0
                    $g_aHandle[$i] = -1
                    ExitLoop
                EndIf
                If $iType = $Wsp_UNSOLICITED_PONG Or $iType = $Wsp_PING_PONG_BUFFER Then ContinueLoop

                ; The echo keeps the FRAME TYPE: _WS_Send decides text or binary from the
                ; AutoIt variable it is given, and a dequeued payload is always binary.
                If $iType = $Wsp_UTF8_MESSAGE Then
                    _WS_Send($hh, BinaryToString($b, 8))
                Else
                    _WS_SendBinary($hh, $b)
                EndIf
                If @error Then
                    ConsoleWrite("send error handle=" & $hh & " step " & @error & "/" & @extended & @CRLF)
                    _WS_Close($hh, 1011, "", 1000)
                    $g_aState[$i] = 0
                    $g_aHandle[$i] = -1
                    ExitLoop
                EndIf
                _WS_Flush($hh, 2000)
                If @error Then
                    ConsoleWrite("flush error handle=" & $hh & " step " & @error & @CRLF)
                    _WS_Close($hh, 1011, "", 1000)
                    $g_aState[$i] = 0
                    $g_aHandle[$i] = -1
                    ExitLoop
                EndIf
            WEnd
            If $g_aState[$i] = 2 And $ePump = 1 Then
                ConsoleWrite("peer gone handle=" & $hh & @CRLF)
                _WS_CloseHandle($hh)
                $g_aState[$i] = 0
                $g_aHandle[$i] = -1
            EndIf
        EndIf
    Next

    ; A turn that found nothing to do sleeps; without this the loop burns the CPU
    ; it needs to read the next socket (measured 547 661 empty turns in 75 s).
    If $iEvents = 0 Then Sleep(2)
WEnd

; Connections still open when the server stops owe the peer a close frame; 1001 is
; the code for "endpoint is going away", and the UDF waits for the answer up to the
; budget given here.
For $i = 0 To $g_iCap - 1
    If $g_aState[$i] = 2 Then
        _WS_Close($g_aHandle[$i], 1001, "server done", 1500)
    ElseIf $g_aState[$i] = 1 Then
        _WS_CloseHandle($g_aHandle[$i])
    EndIf
Next
_WS_CloseListener($hListen)
_WS_Cleanup()
ConsoleWrite("server stopped" & @CRLF)
Exit 0
