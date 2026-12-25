			.386

;-//-- 定数定義 -------------------------------------------------------------
io_wait		macro
		jmp	$+2
		jmp	$+2
		jmp	$+2
		endm

;DebugMode	=	1
Version		equ	" Build 00E"

MAX_PORT	equ	2

TimerIntDef	equ	250			; 40ms
RxFIFOflag	equ	00001000b		; Rx FIFO Empty = 0
RxFIFOharfflag	equ	00010000b		; Rx FIFO HarfFull = 0
TxFIFOflag	equ	00000010b		; Tx FIFO HarfFull = 0
CS_Stat		equ	00010000b		; Tx Disable <- 1
RS_Stat		equ	00000010b		; drop RTS <- 0
FIFOTxStat	equ	00000100b		; Tx Disable <- 1
DTR_Stat	equ	00000001b		; DTR on = 1
Break_flag	equ	01000000b		; SetBreak <- 1
DivLat		equ	10000000b		; Divisor Latch Mask

X_flowflag	equ	00000001b	; 1 -> X off
R_flowflag	equ	00000010b	; 1 -> R off

TFR		equ	08h		; Tx FIFO Register
RFR		equ	08h		; Rx FIFO Register
DLL		equ	08h		; Divisor Latch LSB
DLM		equ	09h		; Divisor Latch MSB
IER		equ	09h		; Interrupt Enable Register
IIR		equ	0ah		; Interrupt Identification Register
FCR		equ	0ah		; FIFO Control Register
LCR		equ	0bh		; Line Control Register
MCR		equ	0ch		; Modem Control Register
LSR		equ	0dh		; Line Status Register
MSR		equ	0eh		; Modem Status Register
SCR		equ	0fh		; Scratch Register

MOR		equ	00h		; MOde select Register
FIR		equ	01h		; FIFO Interrupt Controle Register
FRR		equ	02h		; FIFO Reset Register
SRR		equ	02h		; Status Read Register
TIR		equ	03h		; Timer Interval Register
TCR		equ	04h		; Timer Control Register


;-//-- ＣodeＳegment --------------------------------------------------------
code			segment	use16
			assume	cs:code, ds:code

;-//-- Header area
			org	0
		db	8 dup(?)		; 明示するほどのモノじゃないね

			org	8
			jmp	ColdInitialize

			org	12
			jmp	Initialize

			org	16
		db	'KTXDRV'



;-//-- Initialize -----------------------------------------------------------

;-//-- Cold initialize
; KTX 起動時に 1度だけ呼ばれる
ColdInitialize		proc	far
			pusha
			push	ds
			push	es

			push	cs
			pop	es
	; KTX 内部ワークへのポインタ保存
			mov	word ptr es:KTXWorkSeg, dx
			mov	ds, dx
			mov	si, ax
			mov	di, offset KTXWork
			mov	cx, size _KtxWorkIndex
	; アドレステーブルのコピー
			cld
		rep	movsb

IFDEF	DebugMode
				call	near ptr OpenPortLog
ENDIF

			clc
			pop	es
			pop	ds
			popa

			retf
ColdInitialize	endp


;-//-- Initialize
; ベクタの引っかけ, ポートの決定等
Initialize		proc	far
			jcxz	short InitializeError	; 内蔵ポート指定
			cmp	cx, MAX_PORT
			jbe	short Initialize_s	; 範囲外ポート番号

InitializeError:
			stc
			retf

Initialize_s:
	; 送/受信バッファセグメント取得
			pusha
			push	ds
			push	es

			push	cs
			pop	ds

			mov	es, dx
			mov	bx, ax
			mov	ax, word ptr es:[bx].segRSRecv
			mov	word ptr segRecv, ax
			mov	ax, word ptr es:[bx].numRSRecvMax
			mov	word ptr RecvMax, ax
			mov	ax, word ptr es:[bx].numRSRecvXMax
			mov	word ptr RecvXMax, ax
			mov	ax, word ptr es:[bx].numRSRecvXMin
			mov	word ptr RecvXMin, ax
			mov	ax, word ptr es:[bx].segRSSend
			mov	word ptr segSend, ax
			mov	ax, word ptr es:[bx].numRSSendMax
			mov	word ptr SendMax, ax

	; INT 決定
			mov	bx, word ptr KTXWork.rsIRQNo
			mov	al, byte ptr es:[bx]
			mov	byte ptr UseInt, al

	; ベースポート決定
			mov	bx, word ptr KTXWork.rsBaseAddr
			mov	ax, word ptr es:[bx]
			mov	word ptr BasePort, ax
			test	cx, 1
			jnz	short @f
			add	word ptr BasePort, 100h
	; port 2 なら, base+100h
@@:
	; INT -> IRQ 変換
			mov	al, byte ptr UseInt
			mov	bx, offset VectorValue
			xlat
			mov	byte ptr UseIrq, al
			xor	ah, ah
			mov	dx, 0ah
			cmp	ax, 10h
			jnb	short @f
			add	ax, 8
			mov	dx, 2
@@:
			mov	word ptr IMR, dx	; 書き込み先 PIC
			sub	ax, 10h
			mov	cx, ax
			mov	ah, 1
			shl	ah, cl
			mov	byte ptr IMRValue, ah	; PIC MASK

	; ボードからの割り込み禁止
			in	al, dx
			or	al, ah			; bit ON -> Disable
			out	dx, al

	; フロー制御？
			mov	bx, word ptr KTXWork.numFlow
			mov	ax, word ptr es:[bx]
			mov	word ptr FlowFlag, ax
			test	al, R_flowflag
			setz	al			; Autoflow ON
			shl	al, 3
			or	al, 00000100b
	; R_FlowON -> 00001100b, R_FlowOFF -> 00000100b

	; FIFO enable, Autoflow ??, LevelTriger
			mov	dx, word ptr BasePort
			add	dx, MOR
			out	dx, al

	; 16550 からの全ての割り込み要因を禁止
			pushf
			cli
			mov	dx, word ptr BasePort
			add	dx, IER
			mov	al, 00000000b
			out	dx, al

	; タイマ停止
			mov	dx, word ptr BasePort
			add	dx, TCR
			mov	al, 00000000b
			out	dx, al
			popf

	; FIFO flush
			mov	dx, word ptr BasePort
			add	dx, FRR
			mov	al, 0			; 任意の値で良い
			out	dx, al

	; タイマ周期の決定
;			mov	es, word ptr KTXWorkSeg
			mov	bx, KTXWork.strDrvOpt
			mov	ax, TimerIntDef		; 省略時のデフォ値
			mov	dl, byte ptr es:[bx]
			and	dl, dl
			jz	short Initialize@timerSet	; nul → 抜ける
			cmp	dl, '$'
			je	short Initialize@timer16	; 16進指定

Initialize@timer10:
			sub	dl, 30h
			mov	al, dl

			mov	dl, byte ptr es:[bx+1]
			and	dl, dl
			jz	short Initialize@timerSet
			sub	dl, 30h
			imul	ax, ax, 10
			add	al, dl

			mov	dl, byte ptr es:[bx+2]
			and	dl, dl
			jz	short Initialize@timerSet
			sub	dl, 30h
			imul	ax, ax, 10
			add	al, dl
			jmp	short Initialize@timerSet

Initialize@timer16:
			mov	dl, byte ptr es:[bx+1]
			and	dl, dl
			jz	short Initialize@timerSet
			sub	dl, 30h
			cmp	dl, 10h
			jbe	@f
			sub	dl, 7
			cmp	dl, 10h
			jb	@f
			sub	dl, 20h
@@:
			mov	al, dl
			mov	dl, byte ptr es:[bx+2]
			and	dl, dl
			jz	short Initialize@timerSet
			sub	dl, 30h
			cmp	dl, 10h
			jbe	@f
			sub	dl, 7
			cmp	dl, 10h
			jb	@f
			sub	dl, 20h
@@:
			shl	al, 4
			add	al, dl

Initialize@timerSet:
			mov	byte ptr TimerInterval, al

	; 割り込みベクタ退避
			mov	al, byte ptr UseIrq
			mov	ah, 35h
			int	21h			; get Interrupt Addr
			mov	word ptr orgVect, bx
			mov	word ptr orgVect+2, es

	; 割り込みベクタ設定
			mov	dx, offset RSInt
			mov	ah, 25h
			int	21h		; set Interrupt Addr

			pop	es
			pop	ds
			popa

	; jump table を返す
			mov	bx, cs
			mov	cx, offset tblFunction
			clc

			retf
Initialize		endp


;-//-- Initialize work
; KTX 内部のワークエリアの初期化
InitializeWork		proc	far
			pusha
			push	ds

			push	cs
			pop	ds

			call	near ptr ClearSendFlowFlag
			call	near ptr ClearRecvFlowFlag

			xor	ax, ax
			mov	word  ptr RecvTop, ax
			mov	word  ptr RecvBottom, ax
			mov	word  ptr RecvSize, ax
			mov	word  ptr SendTop, ax
			mov	word  ptr SendBottom, ax
			mov	word  ptr SendSize, ax
	; 送受信バッファクリア

			pop	ds
			popa

			retf
InitializeWork		endp


;-//-- ReInitialize
; 割り込みベクタの設定以外の全ての初期化
ReInitialize		proc	far
			pusha
			push	ds
			push	es

			push	cs
			pop	ds
			mov	es, word ptr KTXWorkSeg

	; 16550 FIFO disable
			mov	dx, word ptr BasePort
			add	dx, FCR
			mov	al, 00000000b
			out	dx, al

	; タイマ周期設定
			mov	dx, word ptr BasePort
			add	dx, TIR
			mov	al, TimerInterval
			out	dx, al

	; 通信パラメータ設定
			mov	bx, word ptr KTXWork.rsStopBit
			mov	al, byte ptr es:[bx]
			mov	bx, offset StopBits
			xlat
			mov	ah, al
			mov	bx, word ptr KTXWork.rsParity
			mov	al, byte ptr es:[bx]
			mov	bx, offset Parity
			xlat
			or	ah, al
			mov	bx, word ptr KTXWork.rsCharLen
			mov	al, byte ptr es:[bx]
			mov	bx, offset CharLen
			xlat
			or	al, ah
			mov	dx, word ptr BasePort
			add	dx, LCR
			out	dx, al

	; RS/ER on
			pushf
			cli
			mov	dx, word ptr BasePort
			add	dx, MCR
			mov	al, 00000011b
			out	dx, al

	; FIFO Interrupt disable/Timer Interrupt enable
			mov	dx, word ptr BasePort
			add	dx, FIR
			mov	al, 00010000b
			out	dx, al

	; 割り込み許可
			mov	dx, word ptr IMR
			in	al, dx
			mov	ah, byte ptr IMRValue
			not	ah
			and	al, ah			; bit OFF -> Enable
			out	dx, al

	; タイマ起動
			mov	dx, word ptr BasePort
			add	dx, TCR
			mov	al,00000001b
			out	dx, al
			popf

			pop	es
			pop	ds
			popa
			retf
ReInitialize		endp


;-//-- Quit
; そのまんま
Quit			proc	far
			pusha
			push	ds
			push	es

			push	cs
			pop	ds

	; ボードからの割り込み禁止
			pushf
			cli
			mov	dx, word ptr IMR
			in	al, dx
			or	al, IMRValue		; bit ON -> Disable
			out	dx, al

	; タイマ停止/割り込み不許可
			mov	dx, word ptr BasePort
			add	dx, TCR
			mov	al, 00000000b
			out	dx, al
			mov	dx, word ptr BasePort
			add	dx, FIR
			mov	al, 00000000b
			out	dx, al
			popf

	; 割り込みベクタ復帰
			push	ds
			mov	ah, 25h
			mov	al, byte ptr UseIrq
			lds	dx, dword ptr orgVect
			int	21h			; set Interrupt Addr
			pop	ds

			mov	es, word ptr KTXWorkSeg
			mov	bx, word ptr KTXWork.endER
			mov	al, byte ptr es:[bx]
	; "終了時の回線切断" endER 判定
			and	al, al
			jz	Quit_s

			mov	dx, word ptr BasePort
			add	dx, MCR
			pushf
			cli
			in	al, dx
			and	al, (not DTR_Stat)
			out	dx, al			; drop DTR
			popf

Quit_s:
			pop	es
			pop	ds
			popa
			retf
Quit			endp


;-//-- Terminate
; KTX 終了時に 1度だけ呼ばれる・・・？
Terminate		proc	far
			retf
Terminate		endp


;-//-- Interrupt ------------------------------------------------------------
;-//-- RSInt
; タイマで飛び出るわりこみるーちん
RSInt			proc	far
			sti
			cld				; 一応

			push	ds
			push	es
			pusha

			push	cs
			pop	ds

			mov	dx, word ptr BasePort
			add	dx, TCR
			mov	al, 00000000b
			out	dx, al			; タイマ停止

;-//-- RecvRoutine
RSIntRecv:
			mov	dx, word ptr BasePort
			add	dx, SRR

			mov	si, word ptr BasePort
			add	si, RFR			; read FIFO port

			mov	es, word ptr segRecv
			mov	di, word ptr RecvBottom

			mov	cx, word ptr RecvMax
			sub	cx, word ptr RecvSize
			jcxz	short RSIntSend
	; KTX Buffer Full → 送信へ
	; cx = 受信可能 byte 数

			mov	bx, cx			; 保存
RSIntRecv@loop:
			in	al, dx			; read SRR
			test	al, RxFIFOflag
			jz	short RSIntRecv@e	; Rx FIFO Empty
	; 受信データなし → 後処理 → 送信へ

			xchg	dx, si
			insb				; read RFR
			xchg	dx, si
			cmp	di, word ptr RecvMax
			jb	short @f
			xor	di, di
	; cmovae	di, 0
@@:
			loop	short RSIntRecv@loop

RSIntRecv@e:
			mov	ax, bx			; (;_;)
			sub	ax, cx
			add	word ptr RecvSize, ax
			mov	word ptr RecvBottom, di

			mov	es, word ptr KTXWorkSeg
			mov	bx, word ptr KTXWork.cpsRecv
			add	word ptr es:[bx], ax

			test	word ptr FlowFlag, X_flowflag
			jnz	short RSIntSend
	; XON/XOFF flow on でなければそのまま送信へ
			mov	ax, word ptr RecvSize
			cmp	ax, word ptr RecvXMax
			jb	short @f
			call	near ptr GetSendFlowFlag
			jnz	short @f
			call	near ptr SetSendFlowFlag
;			call	near ptr dropRTS
			mov	al, 13h			; XOFF
	; 送信停止要求
			mov	dx, word ptr BasePort
			add	dx, TFR
			out	dx, al
	; 送信手法上, FIFO は常に 1byte 以上の空きがある
	; いきなり送出して構わない
@@:


;-//-- SendRoutine
RSIntSend:
			cmp	word ptr SendSize, 0
			je	short RSIntEnd
	; KTX buffer Empty → 終了
			mov	dx, word ptr BasePort
			add	dx, SRR
			in	al, dx			; read SRR
			test	al, TxFIFOflag
			jz	short RSIntEnd
	; Tx FIFO HarfFull → 終了

			mov	cx, word ptr SendMax
			sub	cx, word ptr SendTop
	; バッファ末までの文字数
			cmp	cx, 1024
			jbe	short @f
			mov	cx, 1024
	; 1024byte 以内に丸める
@@:
			cmp	cx, word ptr SendSize
			jbe	short @f
			mov	cx, word ptr SendSize
	; KTX buffer pool <= 1024 なら丸める
	; cmova	cx, word ptr SendSize
@@:
			mov	si, word ptr SendTop
			add	si, cx
			cmp	si, word ptr SendMax
			jb	short @f
			xor	si, si
@@:
			xchg	si, word ptr SendTop
			sub	word ptr SendSize, cx
	; KTX buffer readpoint

			mov	es, word ptr KTXWorkSeg
			mov	bx, word ptr KTXWork.cpsSend
			add	word ptr es:[bx], cx
	; AddSendCps

			push	ds
			mov	dx, word ptr BasePort
			add	dx, TFR
			mov	ds, word ptr segSend
		rep	outsb
			pop	ds
	; Burst output


;-//-- 
RSIntEnd:
			mov	dx, word ptr BasePort
			add	dx, TCR
			mov	al, 00000001b
			out	dx, al			; タイマ再起動

			cmp	byte ptr UseIrq, 10h
			jbe	short RSIntEnd@1

			mov	al, 20h
			out	8, al
			io_wait
			mov	al, 0bh
			out	8, al
			io_wait
			in	al, 8
			and	al, al
			jnz	short RSIntEnd@2
			io_wait

RSIntEnd@1:
			mov	al, 20h
			out	0, al

RSIntEnd@2:
			popa
			pop	es
			pop	ds
			iret
RSInt			endp


;-//-- Data Put/Get ---------------------------------------------------------
PutC			proc	far
			pusha
			push	ds
			push	es

			push	cs
			pop	ds

			mov	dx, word ptr SendSize
			cmp	dx, word ptr SendMax
			jae	short PutC@stc
	; KTX buffer full → 送信断念

			mov	es, word ptr segSend
			mov	bx, word ptr SendBottom
			mov	byte ptr es:[bx], al
IFDEF	DebugMode
				call	near ptr WriteSendLog
ENDIF
			inc	word ptr SendSize
			inc	bx
			cmp	bx, word ptr SendMax
			jb	short @f
			xor	bx, bx
@@:
			mov	word ptr SendBottom, bx

PutC@clc:
			pop	es
			pop	ds
			popa
			clc
			retf

PutC@stc:
			pop	es
			pop	ds
			popa
			stc
			retf
PutC			endp


;-//--
GetC			proc	far
			push	bx
			push	ds
			push	es

			push	cs
			pop	ds

GetC@Retry:
			cmp	word ptr RecvSize, 0
			jz	short GetC@stc
	; KTX buffer empty → 抜ける

			dec	word ptr RecvSize
	; 送信再開要求送出？
	; ax の扱いが面倒なので先に処理する
			test	word ptr FlowFlag, X_flowflag
			jnz	short @f
	; XON/XOFF flow on でなければそのまま抜ける
			mov	ax, word ptr RecvSize
			cmp	ax, word ptr RecvXMin
			ja	short @f
			call	near ptr GetSendFlowFlag
			jz	short @f
			call	near ptr ClearSendFlowFlag
			mov	al, 11h			; XON
			mov	dx, word ptr BasePort
			add	dx, TFR
			out	dx, al
	; 送信手法上, FIFO は常に 1byte 以上の空きがある
	; いきなり送出して構わない
@@:

			mov	es, word ptr segRecv
			mov	bx, word ptr RecvTop
			mov	al, byte ptr es:[bx]
IFDEF	DebugMode
				call	near ptr WriteRecvLog
ENDIF
			inc	bx
			cmp	bx, word ptr RecvMax
			jb	short @f
			xor	bx, bx
@@:
			mov	word ptr RecvTop, bx

	; X flowcode か判定 - 制御
			test	word ptr FlowFlag, X_flowflag
			jnz	short GetC@clc
	; XON/XOFF flow on でなければそのまま抜ける
			cmp	al, 13h			; XOFF
			jne	short @f
			call	near ptr SetRecvFlowFlag
			mov	dx, word ptr BasePort
			add	dx, MCR
			in	al, dx
			or	al, FIFOTxStat
			out	dx, al			; FIFO 転送禁止
			jmp	short GetC@Retry	; もう１つ取ってくる
@@:
			cmp	al, 11h			; XON
			jne	short GetC@clc
			call	near ptr ClearRecvFlowFlag
			mov	dx, word ptr BasePort
			add	dx, MCR
			in	al, dx
			and	al, (not FIFOTxStat)
			out	dx, al			; FIFO 転送許可
			jmp	short GetC@Retry	; もう１つ取ってくる

GetC@clc:
			pop	es
			pop	ds
			pop	bx
			clc
			retf

GetC@stc:
			pop	es
			pop	ds
			pop	bx
			stc
			retf
GetC			endp


;-//-- Baudrate Set/Get -----------------------------------------------------
GetBaudrateTable	proc	far
			mov	ax, MAX_BAUDRATE
			mov	bx, cs
			mov	cx, offset BaudrateTable
			retf
GetBaudrateTable	endp


;-//--
SetBaudrate		proc	far
			push	ds

			push	cs
			pop	ds

			mov	bx, offset BaudrateTable
			mov	cx, MAX_BAUDRATE
SetBaudrate_1:
			cmp	dx, word ptr ds:[bx].BaudValue+2
			jne	short SetBaudrate_no
			cmp	ax, word ptr ds:[bx].BaudValue
			je	short SetBaudrate_ok
	; 386 命令が使えればスマート ... なんだけど意味無し
SetBaudrate_no:
			add	bx, size _tagBaudrate
			loop	SetBaudrate_1
			mov	bx, offset BaudrateDefault
SetBaudrate_ok:
			push	bx
	; 指定レートのアドレス保存
			mov	ax, word ptr ds:[bx].BaudIndex
			mov	bx, offset BaudrateValue
			shl	ax, 1
			add	bx, ax
			mov	dx, word ptr BasePort
			add	dx, LCR

			pushf
			cli
			in	al, dx
			or	al, DivLat
			out	dx, al			; Div Latch mode ON
			mov	ax, word ptr ds:[bx]
			mov	dx, word ptr BasePort
			add	dx, DLL
			out	dx, al			; 分周比下位
			mov	al, ah
			mov	dx, word ptr BasePort
			add	dx, DLM
			out	dx, al			; 分周比上位
			mov	dx, word ptr BasePort
			add	dx, LCR
			in	al, dx
			and	al, (not DivLat)
			out	dx, al			; Div Latch mode OFF
			popf

			pop	bx
			mov	cx, word ptr ds:[bx].BaudMsgPtr
			mov	dx, word ptr ds:[bx].BaudValue+2
			mov	ax, word ptr ds:[bx].BaudValue
			mov	bx, ds

			pop	ds
			retf
SetBaudrate		endp


;-//-- Flow Controle --------------------------------------------------------
FlowStop		proc	far
comment %
			pusha
			push	ds

			push	cs
			pop	ds
			call	near ptr dropRTS

			pop	ds
			popa
%
			retf
FlowStop		endp


FlowStart		proc	far
comment %
			pusha
			push	ds

			push	cs
			pop	ds
			call	near ptr raiseRTS

			pop	ds
			popa
%
			retf
FlowStart		endp


;-//-- get Tx/Rx size -------------------------------------------------------
GetRecvByte		proc	far
			mov	ax, word ptr cs:RecvSize
			retf
GetRecvByte		endp


GetSendByte		proc	far
			mov	ax, word ptr cs:SendSize
			retf
GetSendByte		endp


;-//-- check Modem Status ---------------------------------------------------
checkCTS		proc	far
			push	ax
			push	dx
			mov	dx, word ptr cs:BasePort
			add	dx, MSR
			in	al, dx
			xor	al, CS_Stat
			and	al, CS_Stat
			pop	dx
			pop	ax
	; フラグが残れば良いらしい・・・
			retf
checkCTS		endp


checkCD			proc	far
			push	dx
			mov	dx, word ptr cs:BasePort
			add	dx, MSR
			in	al, dx
			and	ax, 10000000b
			pop	dx
			retf
checkCD			endp


checkDTR		proc	far
			push	ax
			push	dx

			mov	dx, word ptr cs:BasePort
			add	dx, LSR
			in	al, dx
			test	al, 00000001b

			pop	dx
			pop	ax
	; フラグが残れば良いらしい・・・
			retf
checkDTR		endp


;-//-- drop Connection ------------------------------------------------------
offER			proc	far
			push	ax
			push	cx
			push	dx
			push	ds

			push	cs
			pop	ds

			mov	dx, word ptr BasePort
			add	dx, MCR
			pushf
			cli
			in	al, dx
			and	al, (not DTR_Stat)
			out	dx, al			; drop DTR
			popf

			call	near ptr delay

			pushf
			cli
			in	al, dx
			or	al, DTR_Stat
			out	dx, al			; raise DTR
			popf

			pop	ds
			pop	dx
			pop	cx
			pop	ax
			retf
offER			endp


;-//-- Send Break -----------------------------------------------------------
SendBreak		proc	far
			push	ax
			push	cx
			push	dx

			mov	dx, word ptr cs:BasePort
			add	dx, LCR

			pushf
			cli
			in	al, dx
			or	al, Break_flag
			out	dx, al			; SetBreak
			popf

			call	near ptr delay

			pushf
			cli
			in	al, dx
			and	al, (not Break_flag)
			out	dx, al			; ClearBreak
			popf

			pop	dx
			pop	cx
			pop	ax
			retf
SendBreak		endp


;-//-- Get Error ------------------------------------------------------------
GetError		proc	far
			push	dx

			mov	dx, word ptr cs:BasePort
			add	dx, LSR
			in	al, dx
			shr	al, 1
			mov	ah, al
			mov	dl, al
			and	ah, 1			; OverrunError
			shl	ah, 1
			shr	dl, 1
			and	dl, 1			; ParityError
			and	al, 4			; FramingError
			or	al, ah
			or	al, dl
			and	al, 7

			pop	dx
			retf
GetError		endp


;-//-- etc ... --------------------------------------------------------------
Timer			proc	far
			retf
Timer			endp


SendEnable		proc	far
			retf
SendEnable		endp


GetRecvFlowFlag		proc	near
			push	bx
			push	es
			mov	es, word ptr KTXWorkSeg
			mov	bx, word ptr KTXWork.flgXRecv
			cmp	word ptr es:[bx], 0
			pop	es
			pop	bx
			retn
GetRecvFlowFlag		endp


SetRecvFlowFlag		proc	near			; 相手は受信不能 ...
			push	bx
			push	es
			mov	es, word ptr KTXWorkSeg
			mov	bx, word ptr KTXWork.flgXRecv
			mov	word ptr es:[bx], 1
			pop	es
			pop	bx
			retn
SetRecvFlowFlag		endp


ClearRecvFlowFlag	proc	near
			push	bx
			push	es
			mov	es, word ptr KTXWorkSeg
			mov	bx, word ptr KTXWork.flgXRecv
			mov	word ptr es:[bx], 0
			pop	es
			pop	bx
			retn
ClearRecvFlowFlag	endp


SetSendFlowFlag		proc	near			; 送信要求停止中 ...
			push	bx
			push	es
			mov	es, word ptr KTXWorkSeg
			mov	bx, word ptr KTXWork.flgXSend
			mov	word ptr es:[bx], 1
			pop	es
			pop	bx
			retn
SetSendFlowFlag		endp


ClearSendFlowFlag	proc	near
			push	bx
			push	es
			mov	es, word ptr KTXWorkSeg
			mov	bx, word ptr KTXWork.flgXSend
			mov	word ptr es:[bx], 0
			pop	es
			pop	bx
			retn
ClearSendFlowFlag	endp


GetSendFlowFlag		proc	near
			push	bx
			push	es
			mov	es, word ptr KTXWorkSeg
			mov	bx, word ptr KTXWork.flgXSend
			cmp	word ptr es:[bx], 0
			pop	es
			pop	bx
			retn
GetSendFlowFlag		endp


dropRTS			proc	near
comment %
			push	ax
			push	dx

			mov	dx, word ptr BasePort
			add	dx, MCR
			pushf
			cli
			in	al, dx
			and	al, (not RS_Stat)	; drop RTS
			out	dx, al
			popf

			pop	dx
			pop	ax
%
			retn
dropRTS			endp


raiseRTS		proc	near
comment %
			push	ax
			push	dx

			mov	dx, word ptr BasePort
			add	dx, MCR
			pushf
			cli
			in	al, dx
			or	al, RS_Stat
			out	dx, al			; raise RTS
			popf

			pop	dx
			pop	ax
%
			retn
raiseRTS		endp


delay			proc	near
			mov	cx, 40			; アバウト(汗
@delay@loop:
@@:
			in	al, 60h
			test	al, 20h
			jnz	short @b
@@:
			in	al, 60h
			test	al, 20h
			jz	short @b
			loop	short @delay@loop
			retn
delay			endp


;-//-- Ｄebug ---------------------------------------------------------------
IFDEF DebugMode
OpenPortLog		proc	near
			pusha
			push	ds
			push	cs
			pop	ds
			mov	ah, 3ch
			mov	cx, 0
			mov	dx, offset Txname
			int	21h
			mov	word ptr Txhandle, ax
			mov	ah, 3ch
			mov	cx, 0
			mov	dx, offset Rxname
			int	21h
			mov	word ptr Rxhandle, ax
			pop	ds
			popa
			retn
Txname		db		'sendlog.txt', 0
Txhandle	dw		?
Rxname		db		'recvlog.txt', 0
Rxhandle	dw		?
OpenPortLog		endp


WriteSendLog		proc	near
			pusha
			mov	dx, bx
			mov	cx, 1
			mov	bx, word ptr Txhandle
			mov	ah, 40h
			push	ds
			push	es
			pop	ds
			int	21h
			pop	ds
			popa
			retn
WriteSendLog		endp


WriteRecvLog		proc	near
			pusha
			mov	dx, bx
			mov	cx, 1
			mov	bx, word ptr Rxhandle
			mov	ah, 40h
			push	ds
			push	es
			pop	ds
			int	21h
			pop	ds
			popa
			retn
WriteRecvLog		endp
ENDIF

;-//-- ＤataＳegment --------------------------------------------------------

;-//-- structure of baudrate table
_tagBaudrate		struc
BaudValue	dd	?
BaudIndex	dw	?
BaudMsgPtr	dw	?
_tagBaudrate		ends


;-//-- structure of KTX work area
_KtxWorkIndex		struc
flgXSend	dw	?		; send XOFF? 0:FALSE  1:TRUE
flgXRecv	dw	?		; recv XOFF? 0:FALSE  1:TRUE
cpsRecv		dw	?		; recv counter
cpsSend		dw	?		; send counter
endER		dw	?
indexBaudrate	dw	?
numFlow		dw	?		; flow kind
rsStopBit	dw	?		; Stop Bit
rsParity	dw	?		; Parity
rsCharLen	dw	?		; Character length
rsBaseAddr	dw	?		; port Base Address
rsIRQNo		dw	?		; IRQ No.
strDrvOpt	dw	?		; driver option
_KtxWorkIndex		ends


;-//-- structure of KTX serial work area
_KTXRSWORK		struc
segRSRecv	dw	?		; recv buffer segment
numRSRecvXMin	dw	?
numRSRecvXMax	dw	?
numRSRecvMax	dw	?
		dw	?
		dw	?
		dw	?
segRSSend	dw	?		; send buffer segment
numRSSendMax	dw	?
_KTXRSWORK		ends


;-//-- KTX work area address
			even
KTXWorkSeg	dw	?
KTXWork		_KtxWorkIndex	<>


;-//-- Work area
;                    Int 0    1    2    3    4    5
;                       03h  05h  06h  09h  0ah  0ch
VectorValue	db	0bh, 0dh, 0eh, 11h, 12h, 14h
StopBits	db	00000000b	; stop 1bit
		db	00000100b	; stop 1.5bit -> 2bit
		db	00000100b	; stop 2bit
Parity		db	00011000b	; Parity Even
		db	00001000b	; Parity Odd
		db	00000000b	; Parity None
CharLen		db	00000010b	; 8bit char
		db	00000011b	; 7bit char

			align	4
orgVect		dd	?
BasePort	dw	50e0h
segRecv		dw	?		; recv buffer semgnet
RecvMax		dw	?		; recv bufffer size
RecvXMax	dw	?		; 受信停止量
RecvXMin	dw	?		; 受信再開量
RecvTop		dw	0
RecvBottom	dw	0
RecvSize	dw	0
segSend		dw	?		; send buffer semgnet
SendMax		dw	?		; send buffer size
SendTop		dw	0
SendBottom	dw	0
SendSize	dw	0

FlowFlag	dw	?

IMR		dw	?
IMRValue	db	?
UseInt		db	0
UseIrq		db	?
TimerInterval	db	?

;-//-- Function table
			even
tblFunction		label	word
		dw	offset Terminate
		dw	offset InitializeWork
		dw	offset ReInitialize
		dw	offset Quit
		dw	offset PutC
		dw	offset GetC
		dw	offset GetBaudrateTable
		dw	offset SetBaudrate
		dw	offset FlowStop
		dw	offset FlowStart
		dw	offset GetRecvByte
		dw	offset GetSendByte
		dw	offset checkCTS
		dw	offset checkCD
		dw	offset offER
		dw	offset checkDTR
		dw	offset SendBreak
		dw	offset GetError
		dw	offset Timer
		dw	offset SendEnable

;-//-- Baudrate table
BaudrateValue	dw	3072, 1536, 768, 384, 192, 96
		dw	48, 24, 16, 8, 4, 2, 1

BaudrateTable		label	word
		_tagBaudrate <300, 0, offset MsgBaudrate300>
		_tagBaudrate <600, 1, offset MsgBaudrate600>
		_tagBaudrate <1200, 2, offset MsgBaudrate1200>
BaudrateDefault	_tagBaudrate <2400, 3, offset MsgBaudrate2400>
		_tagBaudrate <4800, 4, offset MsgBaudrate4800>
		_tagBaudrate <9600, 5, offset MsgBaudrate9600>
		_tagBaudrate <19200, 6, offset MsgBaudrate19200>
		_tagBaudrate <38400, 7, offset MsgBaudrate38400>
		_tagBaudrate <57600, 8, offset MsgBaudrate57600>
		_tagBaudrate <115200, 9, offset MsgBaudrate115200>
		_tagBaudrate <230400, 10, offset MsgBaudrate230400>
		_tagBaudrate <460800, 11, offset MsgBaudrate460800>
		_tagBaudrate <921600, 12, offset MsgBaudrate921600>
		_tagBaudrate <0, 0, 0>
MAX_BAUDRATE	equ	13

MsgBaudrate300		db	'  300'
MsgBaudrate600		db	'  600'
MsgBaudrate1200		db	' 1200'
MsgBaudrate2400		db	' 2400'
MsgBaudrate4800		db	' 4800'
MsgBaudrate9600		db	' 9600'
MsgBaudrate19200	db	'19200'
MsgBaudrate38400	db	'38400'
MsgBaudrate57600	db	'57600'
MsgBaudrate115200	db	'115.K'
MsgBaudrate230400	db	'230.K'
MsgBaudrate460800	db	'460.K'
MsgBaudrate921600	db	'921.K'

;			db	Version

code			ends
			end
