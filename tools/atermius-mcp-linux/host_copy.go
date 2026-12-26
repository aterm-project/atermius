package main

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"reflect"
	"strings"
)

const maxCopyHosts = 1000

// A copy is a graph of creates. Allocate destination IDs in memory only;
// the public plan is bound to source and target revisions, never secrets.
type copyPlan struct {
	source, target               vaultInfo
	live                         map[string]*vaultRecord
	ids                          map[string]string
	visiting, excluded, accepted map[string]bool
	created                      []*vaultRecord
	rows                         []map[string]any
	conflicts                    []map[string]any
}

func copyIDs(in fields, field, vault string) (map[string]bool, error) {
	result := map[string]bool{}
	if !in.has(field) && field != "host_ids" {
		return result, nil
	}
	list, ok := in[field].([]any)
	if !ok || len(list) > maxCopyHosts || field == "host_ids" && len(list) == 0 {
		return nil, fmt.Errorf("invalid %s list", field)
	}
	for _, raw := range list {
		id, _ := raw.(string)
		id = strings.TrimPrefix(id, vault+"/")
		if !canonicalUUID(id) || result[id] {
			return nil, fmt.Errorf("%s needs distinct IDs in the source Vault", field)
		}
		result[id] = true
	}
	return result, nil
}

func (s *vaultState) planCopy(in fields) (*copyPlan, error) {
	from, to := s.vaults[stringField(in, "source_vault_id")], s.vaults[stringField(in, "target_vault_id")]
	if from.ID == to.ID || from.Status != "active" || to.Status != "active" || !to.CanWrite || !from.hasKey || !to.hasKey {
		return nil, errors.New("select two distinct, active, unlocked Vaults with write access to the target")
	}
	selected, err := copyIDs(in, "host_ids", from.ID)
	if err != nil {
		return nil, err
	}
	excluded, err := copyIDs(in, "exclude_ids", from.ID)
	if err != nil {
		return nil, err
	}
	accepted, err := copyIDs(in, "accept_conflict_ids", from.ID)
	if err != nil {
		return nil, err
	}
	p := &copyPlan{source: from, target: to, ids: map[string]string{}, visiting: map[string]bool{}, excluded: excluded, accepted: accepted,
		live: map[string]*vaultRecord{}, conflicts: []map[string]any{}}
	for key, r := range s.live {
		p.live[key] = r
	}
	for _, id := range sortedKeys(selected) {
		if _, err := p.include(id, kindHost, 0); err != nil {
			return nil, err
		}
	}
	if in["copy_known_hosts"] != false {
		endpoints := map[string]bool{}
		for id := range p.ids {
			r := s.live[from.ID+"/"+id]
			if r.kind != kindHost {
				continue
			}
			view, ok := hostForProtocol(r.data, "ssh")
			if !ok {
				continue
			}
			addr, err := canonicalKnownHost(stringField(view, "address"))
			if err == nil {
				endpoints[fmt.Sprintf("%s:%d", addr, recordInt(view, "port", 22))] = true
			}
		}
		for _, r := range s.of(kindKnownHost, from.ID) {
			if r.data["state"] != "trusted" || excluded[r.id] || !endpoints[fmt.Sprintf("%s:%d", r.data["host"], recordInt(r.data, "port", 0))] {
				continue
			}
			if _, err := p.include(r.id, kindKnownHost, 0); err != nil {
				return nil, err
			}
		}
	}
	return p, nil
}

func (p *copyPlan) include(id, kind string, depth int) (string, error) {
	r := p.live[p.source.ID+"/"+id]
	if r == nil || r.kind != kind || !canonicalUUID(id) {
		return "", fmt.Errorf("missing %s dependency in source Vault", kind)
	}
	if p.excluded[id] {
		return "", fmt.Errorf("required %s %s was excluded", kind, id)
	}
	if mapped := p.ids[id]; mapped != "" {
		return mapped, nil
	}
	if p.visiting[id] || depth > 64 {
		return "", fmt.Errorf("invalid dependency chain at %s", id)
	}
	p.visiting[id] = true
	defer delete(p.visiting, id)
	data := copyRecord(r.data)
	manifest, _ := data["_manifest"].(map[string]any)
	refs, _, err := plaintextObjectRefs(data)
	if err != nil || len(refs) > 0 || manifest["attachments"] != nil && lenList(manifest["attachments"]) != 0 {
		return "", fmt.Errorf("record %s has attachments; copy it in the app", id)
	}
	remap := func(row map[string]any, field, dep string) error {
		old, _, err := fields(row).reference(field)
		if err != nil || old == "" {
			return err
		}
		mapped, err := p.include(old, dep, depth+1)
		if err == nil {
			row[field] = mapped
		}
		return err
	}
	switch kind {
	case kindHost:
		for _, pair := range [][2]string{{"jump_host_id", kindHost}, {"credential_id", kindCredential}, {"group_id", kindGroup}} {
			if err := remap(data, pair[0], pair[1]); err != nil {
				return "", err
			}
		}
		endpoints, err := hostEndpoints(data)
		if err != nil {
			return "", err
		}
		for _, endpoint := range endpoints {
			if err := remap(endpoint, "credential_id", kindCredential); err != nil {
				return "", err
			}
		}
	case kindGroup:
		if err := remap(data, "parent_id", kindGroup); err != nil {
			return "", err
		}
		if err := remap(data, "default_credential_id", kindCredential); err != nil {
			return "", err
		}
	}
	row := map[string]any{"source_id": id, "revision_id": r.revision, "type": kind, "name": r.label()}
	var collisions []string
	for _, key := range sortedKeys(p.live) {
		other := p.live[key]
		if other.vaultID != p.target.ID || other.kind != kind {
			continue
		}
		if kind == kindKnownHost {
			if data["host"] != other.data["host"] || recordInt(data, "port", 0) != recordInt(other.data, "port", 0) {
				continue
			}
			if data["fingerprint"] != other.data["fingerprint"] {
				if data["algorithm"] == other.data["algorithm"] && other.data["state"] == "trusted" {
					return "", fmt.Errorf("conflicting SSH host key %s in the target; review trust before copying", other.id)
				}
				continue
			}
			if other.data["state"] != "trusted" || data["algorithm"] != other.data["algorithm"] {
				return "", errors.New("a selected SSH key is revoked or inconsistent in the target")
			}
		} else {
			if !strings.EqualFold(other.label(), r.label()) && (kind != kindHost || !sameHostAddress(data, other.data)) {
				continue
			}
			data["id"] = other.id
			if !reflect.DeepEqual(data, other.data) {
				if other.revision != "" {
					collisions = append(collisions, other.id)
				}
				continue
			}
		}
		row["action"] = "reuse"
		if other.revision != "" {
			row["target_id"], row["target_revision_id"] = other.id, other.revision
		} else {
			for _, prior := range p.rows {
				if prior["action"] == "create" && p.ids[prior["source_id"].(string)] == other.id {
					row["same_as"] = prior["source_id"]
					break
				}
			}
		}
		p.ids[id] = other.id
		p.rows = append(p.rows, row)
		return other.id, nil
	}
	if len(collisions) > 0 {
		row["similar_target_ids"] = collisions
		if !p.accepted[id] {
			p.conflicts = append(p.conflicts, map[string]any{"source_id": id, "similar_target_ids": collisions})
		}
	}
	dest := &vaultRecord{vaultID: p.target.ID, id: newUUID(), kind: kind, data: data}
	data["id"] = dest.id
	if kind == kindHost {
		projected := vaultState{live: p.live}
		if err := projected.validateHost(data, p.target.ID, dest.id); err != nil {
			return "", fmt.Errorf("host %s: %w", id, err)
		}
	}
	p.live[dest.key()] = dest
	p.ids[id] = dest.id
	p.created = append(p.created, dest)
	row["action"] = "create"
	p.rows = append(p.rows, row)
	return dest.id, nil
}
func lenList(v any) int {
	list, ok := v.([]any)
	if !ok {
		return -1
	}
	return len(list)
}

type copyMember struct {
	ID       string `json:"user_id"`
	Username string `json:"username"`
	Role     string `json:"role"`
	State    string `json:"state"`
}

func (p *copyPlan) report(account, generation string, members []copyMember) (map[string]any, error) {
	shared := p.target.AdminVisible || p.target.OrgID != "" || p.target.Role != "owner"
	for _, m := range members {
		if m.ID != account && m.State != "revoked" {
			shared = true
		}
	}
	out := map[string]any{"source_vault_id": p.source.ID, "target_vault_id": p.target.ID, "target_organization_id": p.target.OrgID,
		"target_shared": shared, "target_admin_visible": p.target.AdminVisible, "target_members": members, "records": p.rows,
		"conflicts": p.conflicts, "ready": len(p.conflicts) == 0, "create_count": len(p.created), "reuse_count": len(p.rows) - len(p.created)}
	// Only immutable IDs and non-secret metadata enter the externally visible digest.
	revisions := map[string]string{}
	for _, r := range p.live {
		if r.vaultID == p.target.ID && r.revision != "" {
			revisions[r.id] = r.revision
		}
	}
	raw, err := json.Marshal([]any{account, generation, p.target.Membership, p.target.Epoch, out, revisions})
	if err != nil {
		return nil, err
	}
	out["plan_digest"] = fmt.Sprintf("%x", sha256.Sum256(raw))
	return out, nil
}

func (s *vaultState) hostCopy(ctx context.Context, in fields, apply bool) (map[string]any, error) {
	p, err := s.planCopy(in)
	if err != nil {
		return nil, err
	}
	var reply struct {
		Members []copyMember `json:"members"`
	}
	if err := cloudJSON(ctx, s.session, "GET", "/api/v1/vaults/"+p.target.ID+"/members", nil, &reply); err != nil {
		return nil, err
	}
	if len(reply.Members) == 0 {
		return nil, errors.New("could not establish the target Vault's membership")
	}
	out, err := p.report(s.session.AccountID, s.generation, reply.Members)
	if err != nil || !apply {
		return out, err
	}
	if in["plan_digest"] != out["plan_digest"] {
		return nil, errors.New("copy plan changed; run host_copy_preview again")
	}
	if len(p.conflicts) > 0 {
		return nil, errors.New("resolve the preview conflicts before copying")
	}
	if out["target_shared"] == true && in["acknowledge_shared_target"] != true {
		return nil, errors.New("confirm sharing these records with the target Vault members")
	}
	for i, r := range p.created {
		if _, err := s.commit(ctx, p.target.ID, r.id, "", "create", r.data); err != nil {
			return nil, fmt.Errorf("%d records confirmed before interruption; preview again to resume: %w", i, err)
		}
	}
	out["target_ids"] = p.ids
	out["created"] = len(p.created)
	return out, nil
}
