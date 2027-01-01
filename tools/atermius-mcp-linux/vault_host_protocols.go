package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// Tools that shape multi-protocol Hosts (docs/MULTI-PROTOCOL-HOSTS.md):
// host_protocol_set, host_protocol_remove and host_merge.

// endpointInputs are the host_protocol_set fields that describe one
// protocol's endpoint, with the host_update field each one maps to.
var endpointInputs = map[string]string{
	"port": "port", "username": "username", "password": "password", "private_key": "private_key",
	"passphrase": "passphrase", "credential": "credential_id", "clear_login": "clear_login", "port_forwards": "port_forwards",
}

// setHostProtocol adds one protocol to a saved Host or changes its port and
// login; make_default makes it the protocol a plain connection uses.
func (s *vaultState) setHostProtocol(ctx context.Context, in fields) (map[string]any, error) {
	protocol, _, err := in.text("protocol")
	if err != nil {
		return nil, err
	}
	if !knownHostProtocol(protocol) {
		return nil, errors.New("protocol must be ssh, rdp, vnc, telnet or adb")
	}
	makeDefault, _, err := in.boolean("make_default")
	if err != nil {
		return nil, err
	}
	changes := fields{}
	for input, field := range endpointInputs {
		if value, ok := in[input]; ok {
			changes[field] = value
		}
	}
	added := false
	result, err := s.update(ctx, in, kindHost, "host", func(host *vaultRecord, record map[string]any) error {
		if _, err := hostEndpoints(record); err != nil {
			return err
		}
		var view map[string]any
		if hostSupports(record, protocol) {
			if len(changes) == 0 && (!makeDefault || hostProtocol(record) == protocol) {
				return fmt.Errorf("nothing to change: give port, username, a login or make_default for %s", protocolLabel(protocol))
			}
			view, _ = hostForProtocol(record, protocol)
		} else {
			added = true
			view = copyRecord(record)
			setActiveEndpoint(view, map[string]any{"protocol": protocol, "port": defaultPort(protocol), "username": "", "auth_kind": "password"})
		}
		// The same field rules as host_update, applied to this protocol.
		if err := s.applyHost(view, changes, host.vaultID, false); err != nil {
			return err
		}
		if err := hostWithEndpoint(record, activeEndpoint(view)); err != nil {
			return err
		}
		if makeDefault {
			if err := hostWithDefault(record, protocol); err != nil {
				return err
			}
		}
		return s.validateHost(record, host.vaultID, host.id)
	})
	if err != nil {
		return nil, err
	}
	result["protocol_added"] = added
	return result, nil
}

// removeHostProtocol removes one protocol from a saved Host. Removing the
// default promotes the first remaining one in ssh, rdp, vnc, telnet, adb order.
func (s *vaultState) removeHostProtocol(ctx context.Context, in fields) (map[string]any, error) {
	protocol, _, err := in.text("protocol")
	if err != nil {
		return nil, err
	}
	if !knownHostProtocol(protocol) {
		return nil, errors.New("protocol must be ssh, rdp, vnc, telnet or adb")
	}
	return s.update(ctx, in, kindHost, "host", func(host *vaultRecord, record map[string]any) error {
		if err := hostWithout(record, protocol); err != nil {
			return err
		}
		return s.validateHost(record, host.vaultID, host.id)
	})
}

// protocolManifestKeys are the manifest settings that describe how one
// protocol connects; a merge moves them with their protocol when the target
// lacks them (host_merge.dart).
var protocolManifestKeys = map[string][]string{
	"rdp": {"rdp_settings_v1"},
	"vnc": {"vnc_settings_v1"},
	"ssh": {"ssh_legacy_algorithms"},
}

func hostSummary(record *vaultRecord) map[string]any {
	return map[string]any{"id": record.key(), "name": record.label(), "protocols": hostProtocols(record.data)}
}

func stringList(raw any) []string {
	var list []string
	switch typed := raw.(type) {
	case []string:
		list = append(list, typed...)
	case []any:
		for _, item := range typed {
			if text, ok := item.(string); ok {
				list = append(list, text)
			}
		}
	}
	return list
}

// mergeHosts folds Hosts at the same address into one, like the app's
// planHostMerge and repointJumpHosts: every other Host whose protocols are
// all new to the target is absorbed whole, Hosts that jumped through an
// absorbed Host jump through the target, and the absorbed Hosts move to the
// recycle bin.
func (s *vaultState) mergeHosts(ctx context.Context, in fields) (map[string]any, error) {
	target, err := s.named(in, kindHost, "host")
	if err != nil {
		return nil, err
	}
	if _, err := hostEndpoints(target.data); err != nil {
		return nil, fmt.Errorf("%s: %w", target.label(), err)
	}
	skipped := []map[string]any{}
	skip := func(other *vaultRecord, reason string) {
		row := hostSummary(other)
		row["reason"] = reason
		skipped = append(skipped, row)
	}
	var candidates []*vaultRecord
	if raw, given := in["others"]; given {
		list, ok := raw.([]any)
		if !ok {
			return nil, errors.New("others must be a list of host IDs or names")
		}
		seen := map[string]bool{}
		for _, item := range list {
			reference, ok := item.(string)
			if !ok {
				return nil, errors.New("others must be a list of host IDs or names")
			}
			other, err := s.find(kindHost, reference, target.vaultID)
			if err != nil {
				if elsewhere, again := s.find(kindHost, reference, ""); again == nil && elsewhere.vaultID != target.vaultID {
					if !seen[elsewhere.key()] {
						seen[elsewhere.key()] = true
						skip(elsewhere, "it is in another Vault; only Hosts of one Vault merge")
					}
					continue
				}
				return nil, fmt.Errorf("others: %w", err)
			}
			if !seen[other.key()] {
				seen[other.key()] = true
				candidates = append(candidates, other)
			}
		}
	} else {
		candidates = s.sameAddressHosts(target.vaultID, target.data)
	}

	merged := copyRecord(target.data)
	var absorbed []*vaultRecord
	for _, other := range candidates {
		if other.id == target.id {
			continue
		}
		if _, err := hostEndpoints(other.data); err != nil {
			skip(other, err.Error())
			continue
		}
		offered := hostProtocols(merged)
		var overlap []string
		for _, protocol := range hostProtocols(other.data) {
			if hostSupports(merged, protocol) {
				overlap = append(overlap, protocolLabel(protocol))
			}
		}
		switch {
		case !sameHostAddress(merged, other.data):
			skip(other, "it has another address")
			continue
		case len(overlap) > 0:
			skip(other, fmt.Sprintf("the merged Host already offers %s; two logins of one protocol stay two Hosts", strings.Join(overlap, ", ")))
			continue
		case len(offered)+len(hostProtocols(other.data)) > len(hostProtocolOrder):
			skip(other, "the merged Host cannot offer more protocols")
			continue
		}
		endpoints, _ := hostEndpointList(other.data)
		for _, endpoint := range endpoints {
			if err := hostWithEndpoint(merged, copyRecord(endpoint)); err != nil {
				return nil, err
			}
		}
		manifest := map[string]any{}
		if current, ok := merged["_manifest"].(map[string]any); ok {
			for key, value := range current {
				manifest[key] = value
			}
		}
		otherManifest, _ := other.data["_manifest"].(map[string]any)
		for _, protocol := range hostProtocols(other.data) {
			for _, key := range protocolManifestKeys[protocol] {
				value, present := otherManifest[key]
				if _, taken := manifest[key]; present && value != nil && !taken {
					manifest[key] = copyJSON(value)
				}
			}
		}
		if len(manifest) == 0 {
			delete(merged, "_manifest")
		} else {
			merged["_manifest"] = manifest
		}
		tags := []any{}
		lower := map[string]bool{}
		for _, tag := range stringList(merged["tags"]) {
			tags = append(tags, tag)
			lower[strings.ToLower(tag)] = true
		}
		for _, tag := range stringList(other.data["tags"]) {
			if !lower[strings.ToLower(tag)] {
				tags = append(tags, tag)
				lower[strings.ToLower(tag)] = true
			}
		}
		merged["tags"] = tags
		merged["is_favorite"] = merged["is_favorite"] == true || other.data["is_favorite"] == true
		absorbed = append(absorbed, other)
	}
	if len(absorbed) == 0 {
		return map[string]any{"merged": s.hostView(target), "absorbed": []any{}, "skipped": skipped,
			"note": "Nothing was merged: no other Host at this address offers only protocols the Host lacks."}, nil
	}

	gone := map[string]bool{}
	for _, other := range absorbed {
		gone[other.id] = true
	}
	// The merged Host never jumps through itself.
	if gone[stringField(merged, "jump_host_id")] {
		merged["jump_host_id"] = nil
	}
	edits := map[string]map[string]any{target.id: merged}
	for _, host := range s.of(kindHost, target.vaultID) {
		if host.id != target.id && !gone[host.id] && gone[stringField(host.data, "jump_host_id")] {
			repointed := copyRecord(host.data)
			repointed["jump_host_id"] = target.id
			edits[host.id] = repointed
		}
	}
	if err := s.validateHostRecord(merged, target.vaultID); err != nil {
		return nil, fmt.Errorf("the merged Host would be invalid, so nothing was changed: %w", err)
	}
	if err := s.checkJumpRoutes(target.vaultID, edits, gone); err != nil {
		return nil, fmt.Errorf("the merge would break a jump host route, so nothing was changed: %w", err)
	}

	revision, err := s.commit(ctx, target.vaultID, target.id, target.revision, "update", merged)
	if err != nil {
		return nil, err
	}
	target.data, target.revision = merged, revision
	var absorbedNames []string
	for _, other := range absorbed {
		absorbedNames = append(absorbedNames, other.key())
	}
	repointedRows := []map[string]any{}
	for _, id := range sortedKeys(edits) {
		if id == target.id {
			continue
		}
		host := s.live[target.vaultID+"/"+id]
		revision, err := s.commit(ctx, host.vaultID, host.id, host.revision, "update", edits[id])
		if err != nil {
			return nil, fmt.Errorf("%s now offers the absorbed protocols, but pointing %s at it as its jump host failed: %w; "+
				"set its jump_host_id with host_update, then delete %s with host_delete", target.label(), host.label(), err,
				strings.Join(absorbedNames, ", "))
		}
		host.data, host.revision = edits[id], revision
		repointedRows = append(repointedRows, map[string]any{"id": host.key(), "name": host.label()})
	}
	absorbedRows := []map[string]any{}
	for _, other := range absorbed {
		row := hostSummary(other)
		removed, err := s.remove(ctx, other)
		if err != nil {
			return nil, fmt.Errorf("%s now offers the absorbed protocols, but deleting %s failed: %w; delete it with host_delete",
				target.label(), other.key(), err)
		}
		forgetLocalHostCopies(other.id)
		row["deleted_revision_id"] = removed["deleted_revision_id"]
		absorbedRows = append(absorbedRows, row)
	}
	return map[string]any{"merged": s.hostView(target), "absorbed": absorbedRows, "skipped": skipped,
		"repointed_jump_hosts": repointedRows,
		"note":                 "The absorbed Hosts are in the recycle bin; record_restore brings one back."}, nil
}

// forgetLocalHostCopies removes this terminal's copy of a deleted Host's
// SSH keys and known_hosts cache.
func forgetLocalHostCopies(hostID string) {
	if dir, err := accountDir(); err == nil && canonicalUUID(hostID) {
		os.RemoveAll(filepath.Join(dir, "ssh", hostID))
	}
}
