package forge

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
)

// OpenPull is an open pull request as a listing gives it.
type OpenPull struct {
	Pull
	// HeadRepo is the repository the head branch is in, owner/name, and
	// empty when that is gone.
	HeadRepo string
	// BaseRepo is the repository it is opened in, by the name it has now: a
	// renamed one is still listed under its old name.
	BaseRepo string
}

// OpenPulls lists a repository's open pull requests, every page of them.
func (g *GH) OpenPulls(ctx context.Context, repo string) ([]OpenPull, error) {
	if err := words(repoName, repo); err != nil {
		return nil, err
	}
	var open []OpenPull
	err := g.paginated(ctx, func(page json.RawMessage) error {
		var js []pullJSON
		if err := json.Unmarshal(page, &js); err != nil {
			return fmt.Errorf("forge: the forge's answer could not be read: %w", err)
		}
		if js == nil {
			return errors.New("forge: the forge's answer is no list")
		}
		for _, j := range js {
			p, err := j.pull()
			if err != nil {
				return err
			}
			if !p.Open {
				return fmt.Errorf("forge: the list of open pull requests holds #%s, which is not open", p.Number)
			}
			if j.Base.Repo == nil || j.Base.Repo.FullName == "" {
				return fmt.Errorf("forge: #%s names no repository it is opened in", p.Number)
			}
			o := OpenPull{Pull: p, BaseRepo: j.Base.Repo.FullName}
			if j.Head.Repo != nil {
				o.HeadRepo = j.Head.Repo.FullName
			}
			open = append(open, o)
		}
		return nil
	}, "repos/"+repo+"/pulls?state=open&per_page=100")
	if err != nil {
		return nil, err
	}
	return open, nil
}
