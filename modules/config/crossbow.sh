#!/usr/bin/ksh93
# crossbow.sh <spec> start (SMF site/solnix-crossbow, modules/config/crossbow.nix): make the generation's etherstubs, VNICs
# and flows, all temporary (-t), and delete the ones this service made earlier that the generation no longer declares.
# Spec lines:  stub <name> | vnic <name> <over> <mac|-> <vlan|-> <props|-> | flow <name> <link> <attrs> <props|->
# State (/etc/svc/volatile, gone with the temporary links at reboot): the spec line each object was made from. An object
# that exists but is not in the state was made by someone else: it is used as is and never changed or deleted.
# A line that differs from the state's (another link, MAC, VLAN or match) re-creates the object; props are set every run.
# Exit 1 when a declared object could not be made (SMF retries, then maintenance); a stale delete that fails only logs.
export PATH=${CROSSBOW_PATH:+$CROSSBOW_PATH:}/usr/sbin:/usr/bin:/sbin	# CROSSBOW_PATH: the test's stub dladm/flowadm
SPEC=${1:?usage: crossbow.sh <spec> start}
ST=${CROSSBOW_STATE:-/etc/svc/volatile/solnix-crossbow.state}
log() { print -r -- "solnix-crossbow: $*"; }
typeset -A want had kind=([stub]=etherstub [vnic]=vnic [flow]=flow)
# what makes an object: its spec line without the props (the last field); a props change is applied in place
ident() { [[ $1 == stub.* ]] && print -r -- "$2" || print -r -- "${2% *}"; }
rc=0
while read -r k n rest; do [[ -n $n ]] && want[$k.$n]="$k $n $rest"; done < "$SPEC"
[[ -f $ST ]] && while read -r k n rest; do [[ -n $n ]] && had[$k.$n]="$k $n $rest"; done < "$ST"
save() { for x in "${!had[@]}"; do print -r -- "${had[$x]}"; done > "$ST.n" && mv -f "$ST.n" "$ST"; }
exists() { case $1 in stub) dladm show-etherstub "$2" > /dev/null 2>&1 ;; vnic) dladm show-vnic "$2" > /dev/null 2>&1 ;;
	flow) flowadm show-flow "$2" > /dev/null 2>&1 ;; esac; }
drop() {   # $1 kind, $2 name: delete an object this service made
	exists $1 $2 || { unset "had[$1.$2]"; return 0; }
	case $1 in stub) dladm delete-etherstub -t "$2" ;; vnic) dladm delete-vnic -t "$2" ;; flow) flowadm remove-flow -t "$2" ;; esac 2>&1 &&
	    { log "deleted ${kind[$1]} $2"; unset "had[$1.$2]"; } || log "WARNING: could not delete $1 $2 (in use?); kept for the next run"
}
# 1. stale or changed objects this service made: flows first, then VNICs, then etherstubs (a link goes after its users)
for k in flow vnic stub; do
	for x in "${!had[@]}"; do
		[[ $x == $k.* ]] || continue
		[[ -n ${want[$x]} && $(ident $x "${want[$x]}") == "$(ident $x "${had[$x]}")" ]] && continue
		# a VNIC re-made over another link takes its flows' state with it: they are re-added below
		[[ $k == vnic ]] && for f in "${!had[@]}"; do [[ $f == flow.* && $(print -r -- "${had[$f]}" | cut -d' ' -f3) == "${x#vnic.}" ]] && drop flow "${f#flow.}"; done
		drop $k "${x#$k.}"
	done
done
save
# 2. the declared objects, in dependency order
setprops() {   # $1 kind (vnic|flow), $2 name, $3 props or -
	typeset cmd=dladm set=set-linkprop reset=reset-linkprop p
	[[ $1 == flow ]] && { cmd=flowadm set=set-flowprop reset=reset-flowprop; }
	[[ $3 != - ]] && { $cmd $set -t -p "$3" "$2" || { log "FAILED $set $3 on $2"; rc=1; }; }
	[[ -n ${had[$1.$2]} ]] || return 0	# never reset another owner's props
	had[$1.$2]=${want[$1.$2]}
	for p in maxbw priority; do [[ $3 == *$p=* ]] || $cmd $reset -t -p $p "$2" > /dev/null 2>&1; done
}
for x in "${!want[@]}"; do [[ $x == stub.* ]] || continue; n=${x#stub.}
	exists stub $n && { [[ -n ${had[$x]} ]] || log "etherstub $n exists (not made here): used as is"; continue; }
	dladm create-etherstub -t "$n" && { had[$x]=${want[$x]}; log "created etherstub $n"; } || { log "FAILED etherstub $n"; rc=1; }
done
save
for x in "${!want[@]}"; do [[ $x == vnic.* ]] || continue
	print -r -- "${want[$x]}" | read -r _ n over mac vlan props
	if exists vnic $n; then
		[[ -n ${had[$x]} ]] || log "vnic $n exists (not made here): used as is"
	else
		set -A a -- -t -l "$over"
		[[ $mac != - ]] && a+=(-m "$mac")
		[[ $vlan != - ]] && a+=(-v "$vlan")
		dladm create-vnic "${a[@]}" "$n" && { had[$x]=${want[$x]}; log "created vnic $n over $over"; } || { log "FAILED vnic $n over $over"; rc=1; continue; }
	fi
	setprops vnic $n "$props"
done
save
for x in "${!want[@]}"; do [[ $x == flow.* ]] || continue
	print -r -- "${want[$x]}" | read -r _ n link attrs props
	if exists flow $n; then
		[[ -n ${had[$x]} ]] || log "flow $n exists (not made here): used as is"
	else
		flowadm add-flow -t -l "$link" -a "$attrs" "$n" && { had[$x]=${want[$x]}; log "created flow $n on $link ($attrs)"; } || { log "FAILED flow $n on $link"; rc=1; continue; }
	fi
	setprops flow $n "$props"
done
save
exit $rc
