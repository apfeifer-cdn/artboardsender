import { LightningElement, track } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import basePath from '@salesforce/community/basePath';
import getReviewPageData  from '@salesforce/apex/ArtboardReviewController.getReviewPageData';
import submitReview       from '@salesforce/apex/ArtboardReviewController.submitReview';
import dropStyle          from '@salesforce/apex/ArtboardReviewController.dropStyle';
import restoreStyle       from '@salesforce/apex/ArtboardReviewController.restoreStyle';
import submitQuoteRequest      from '@salesforce/apex/ArtboardReviewController.submitQuoteRequest';
import submitSpecSampleRequest from '@salesforce/apex/ArtboardReviewController.submitSpecSampleRequest';
import getVersionHistory  from '@salesforce/apex/ArtboardReviewController.getVersionHistory';

// Download links come from ContentDistribution.ContentDownloadUrl.
const ALLOWED_DOWNLOAD_HOST_SUFFIX  = '.my.salesforce.com';
const ALLOWED_DOWNLOAD_PATH_PREFIX  = '/sfc/dist/version/download/';
const DOWNLOAD_SPACING_MS           = 500;

export default class ArtboardReviewPage extends NavigationMixin(LightningElement) {

    @track pageState    = 'loading'; // loading | error | ready | submitted
    @track branding     = {};
    @track session      = {};
    @track artboards    = [];
    @track errorMessage = null;
    @track reviewerName = '';
    @track lightboxSrc  = null;
    @track validationMessage = null;
    @track isSubmitting = false;

    // Quote modal state
    @track showQuoteModal          = false;
    @track quoteQuantity           = null;
@track quoteValidationMessage  = null;
    @track isQuoteSubmitting       = false;
    _quoteArtboardName             = null;
    _quoteArtboardId               = null;

    // Spec sample modal state
    @track showSpecSampleModal         = false;
    @track isSpecSampleSubmitting      = false;
    @track specSampleValidationMessage = null;
    _specSampleArtboardName            = null;
    _specSampleArtboardId              = null;

    // Map of artboardId → { action, comment }
    _decisions = {};
    _token     = null;
    _isDownloading = false;

    // ─── Lifecycle ────────────────────────────────────────────────────────────

    connectedCallback() {
        this._token = this._getTokenFromUrl();
        if (!this._token) {
            this.errorMessage = 'No review token found in the URL. Please use the link from your email.';
            this.pageState = 'error';
            return;
        }
        this._loadReviewData(this._token);
    }

    // ─── Computed States ──────────────────────────────────────────────────────

    get isLoading()   { return this.pageState === 'loading'; }
    get isError()     { return this.pageState === 'error'; }
    get isReady()     { return this.pageState === 'ready'; }
    get isSubmitted() { return this.pageState === 'submitted'; }

    // ─── Computed Styles ──────────────────────────────────────────────────────

    get quoteArtboardLabel() {
        return this._quoteArtboardName || 'this style';
    }

    get specSampleArtboardLabel() {
        return this._specSampleArtboardName || 'this style';
    }

    // ─── Download helpers ─────────────────────────────────────────────────────

    get allSelected() {
        return this.artboards.length > 0 && this.artboards.every(ab => ab.selected);
    }

    get noFilesSelected() {
        return !this.artboards.some(ab => ab.selected && ab.fileDownloadUrl);
    }

    get selectedCountLabel() {
        const count = this.artboards.filter(ab => ab.selected).length;
        return count > 0 ? count + ' selected' : '';
    }

    // ─── Data Loading ─────────────────────────────────────────────────────────

    async _loadReviewData(token) {
        try {
            const data = await getReviewPageData({ token });
            if (!data.isValid) {
                this.errorMessage = data.errorMessage;
                this.pageState = 'error';
                return;
            }

            this.branding = data.branding || {};
            this.template.host.style.setProperty('--brand-color', this.branding.primaryColor || '#1B4F9E');
            this.template.host.style.setProperty('--brand-text-color', this.branding.textColor || '#FFFFFF');
            this.session  = data.session  || {};
            this.artboards = (data.artboards || []).map(ab => ({
                ...ab,
                commentFieldId     : 'comment-' + ab.artboardId,
                approveButtonClass : 'decision-btn decision-btn--approve',
                changesButtonClass : 'decision-btn decision-btn--changes',
                imageClass         : 'artboard-image',
                showCommentBox     : false,
                comment            : '',
                selected           : false,
                isDropped          : false,
                cardClass          : 'artboard-card',
                showVersionHistory : false,
                versionArrow       : '▾',
                versionHistory     : [],
                versionHistoryLoading : false
            }));
            this.pageState = 'ready';
        } catch (error) {
            this.errorMessage = 'Unable to load your review. Please try again or contact your representative.';
            this.pageState = 'error';
            console.error('artboardReviewPage load error:', error);
        }
    }

    // ─── Reviewer Name ────────────────────────────────────────────────────────

    handleReviewerNameChange(event) {
        this.reviewerName = event.target.value;
    }

    // ─── File Selection ───────────────────────────────────────────────────────

    handleSelectAll(event) {
        const checked = event.target.checked;
        this.artboards = this.artboards.map(ab => ({ ...ab, selected: checked }));
    }

    handleSelectArtboard(event) {
        const artboardId = event.target.dataset.artboardId;
        const checked    = event.target.checked;
        this.artboards = this.artboards.map(ab =>
            ab.artboardId === artboardId ? { ...ab, selected: checked } : ab
        );
    }

    // ─── Download Selected ────────────────────────────────────────────────────
    //
    // Files are ContentDistribution links on the org's My Domain
    // (*.my.salesforce.com), a different origin from the site's custom domain.
    // Salesforce doesn't send CORS headers on those links, so fetch() can't
    // read the bytes and a client-side ZIP isn't possible. Instead, let the
    // browser follow each link: the server responds with
    // Content-Disposition: attachment, so the file downloads and the page stays.

    async handleDownloadSelected() {
        if (this._isDownloading) return; // ignore double-clicks while a batch runs

        const toDownload = this.artboards.filter(ab => ab.selected && ab.fileDownloadUrl);
        if (toDownload.length === 0) return;

        this._isDownloading = true;
        const failed = [];
        try {
            for (let i = 0; i < toDownload.length; i++) {
                const ab = toDownload[i];
                try {
                    this._triggerDownload(this._validateDownloadUrl(ab.fileDownloadUrl));
                } catch (err) {
                    failed.push(ab.artboardName || ab.artboardId);
                    console.error('Download failed for artboard', ab.artboardId, err);
                }
                if (i < toDownload.length - 1) {
                    // Browsers throttle back-to-back downloads; space them out.
                    // eslint-disable-next-line @lwc/lwc/no-async-operation
                    await new Promise(resolve => setTimeout(resolve, DOWNLOAD_SPACING_MS));
                }
            }
        } finally {
            this._isDownloading = false;
        }

        if (failed.length) {
            alert('These files could not be downloaded: ' + failed.join(', ')
                + '. Please try again or contact your representative.');
        }
    }

    /**
     * Only follow https ContentDistribution download links on a Salesforce
     * My Domain (production or sandbox). Rejects javascript:, data:, and any
     * other host so bad data from the server can't send the reviewer elsewhere.
     */
    _validateDownloadUrl(raw) {
        let url;
        try {
            url = new URL(raw);
        } catch (e) {
            throw new Error('Malformed download URL');
        }
        if (url.protocol !== 'https:'
            || !url.hostname.endsWith(ALLOWED_DOWNLOAD_HOST_SUFFIX)
            || !url.pathname.startsWith(ALLOWED_DOWNLOAD_PATH_PREFIX)) {
            throw new Error('Rejected download URL: ' + url.origin + url.pathname);
        }
        return url.href;
    }

    _triggerDownload(href) {
        const anchor = document.createElement('a');
        anchor.href = href;
        // The page URL carries the review token; don't send it to the file host.
        anchor.referrerPolicy = 'no-referrer';
        anchor.rel = 'noopener noreferrer';
        anchor.style.display = 'none';
        document.body.appendChild(anchor); // Firefox requires the anchor in the DOM
        anchor.click();
        anchor.remove();
    }

    // ─── Decision Handling ────────────────────────────────────────────────────

    handleDecision(event) {
        const artboardId = event.target.dataset.artboardId;
        const action     = event.target.dataset.action;

        this._decisions[artboardId] = { action, comment: this._decisions[artboardId]?.comment || '' };

        this.artboards = this.artboards.map(ab => {
            if (ab.artboardId !== artboardId) return ab;
            const isApprove = action === 'Approved';
            const isChanges = action === 'Changes Requested';
            return {
                ...ab,
                approveButtonClass : 'decision-btn decision-btn--approve' + (isApprove ? ' decision-btn--selected' : ''),
                changesButtonClass : 'decision-btn decision-btn--changes' + (isChanges ? ' decision-btn--selected' : ''),
                showCommentBox     : isChanges,
                cardClass          : 'artboard-card artboard-card--' + (isApprove ? 'approved' : 'changes'),
                comment            : isApprove ? '' : ab.comment
            };
        });

        this.validationMessage = null;
    }

    handleCommentChange(event) {
        const artboardId = event.target.dataset.artboardId;
        const comment    = event.target.value;

        if (this._decisions[artboardId]) {
            this._decisions[artboardId].comment = comment;
        }

        this.artboards = this.artboards.map(ab => {
            if (ab.artboardId !== artboardId) return ab;
            return { ...ab, comment };
        });
    }

    // ─── Drop / Restore ───────────────────────────────────────────────────────

    async handleDrop(event) {
        const artboardId = event.target.dataset.artboardId;
        try {
            await dropStyle({ token: this._token, artboardId });
            // Mark as dropped in local state; remove any pending decision
            delete this._decisions[artboardId];
            this.artboards = this.artboards.map(ab => {
                if (ab.artboardId !== artboardId) return ab;
                return {
                    ...ab,
                    isDropped          : true,
                    cardClass          : 'artboard-card artboard-card--dropped',
                    imageClass         : 'artboard-image artboard-image--dropped',
                    showCommentBox     : false,
                    approveButtonClass : 'decision-btn decision-btn--approve',
                    changesButtonClass : 'decision-btn decision-btn--changes'
                };
            });
            this.validationMessage = null;
        } catch (err) {
            console.error('Drop failed:', err);
            alert('Unable to drop this style. Please try again.');
        }
    }

    async handleRestore(event) {
        const artboardId = event.target.dataset.artboardId;
        try {
            await restoreStyle({ token: this._token, artboardId });
            this.artboards = this.artboards.map(ab => {
                if (ab.artboardId !== artboardId) return ab;
                return {
                    ...ab,
                    isDropped  : false,
                    cardClass  : 'artboard-card',
                    imageClass : 'artboard-image'
                };
            });
        } catch (err) {
            console.error('Restore failed:', err);
            alert('Unable to restore this style. Please try again.');
        }
    }

    // ─── Version History ──────────────────────────────────────────────────────

    async handleVersionToggle(event) {
        const artboardId = event.currentTarget.dataset.artboardId;
        const ab = this.artboards.find(a => a.artboardId === artboardId);
        if (!ab) return;

        if (ab.showVersionHistory) {
            // Close
            this.artboards = this.artboards.map(a =>
                a.artboardId === artboardId
                    ? { ...a, showVersionHistory: false, versionArrow: '▾' }
                    : a
            );
            return;
        }

        // Open and load if not already loaded
        this.artboards = this.artboards.map(a =>
            a.artboardId === artboardId
                ? { ...a, showVersionHistory: true, versionArrow: '▴', versionHistoryLoading: true }
                : a
        );

        try {
            const history = await getVersionHistory({ token: this._token, artboardId });
            const enriched = (history || []).map(v => ({
                ...v,
                rowClass: v.isCurrent ? 'version-row version-row--current' : 'version-row',
                reviewActionLabel: v.reviewAction === 'Approved'          ? '✓ Approved'
                                 : v.reviewAction === 'Changes Requested' ? '↩ Changes Requested'
                                 : null,
                actionBadgeClass: v.reviewAction === 'Approved'
                    ? 'version-action-badge version-action-badge--approved'
                    : v.reviewAction === 'Changes Requested'
                    ? 'version-action-badge version-action-badge--changes'
                    : 'version-action-badge',
            }));
            this.artboards = this.artboards.map(a =>
                a.artboardId === artboardId
                    ? { ...a, versionHistory: enriched, versionHistoryLoading: false }
                    : a
            );
        } catch (err) {
            console.error('Version history load failed:', err);
            this.artboards = this.artboards.map(a =>
                a.artboardId === artboardId
                    ? { ...a, versionHistory: [], versionHistoryLoading: false }
                    : a
            );
        }
    }

    handleVersionPreview(event) {
        const url = event.currentTarget.dataset.url;
        if (url) this.lightboxSrc = url;
    }

    handleVersionThumbnailError(event) {
        event.target.style.display = 'none';
    }

    // ─── Request a Spec Sample ────────────────────────────────────────────────

    handleSpecSample(event) {
        this._specSampleArtboardName       = event.currentTarget.dataset.artboardName || null;
        this._specSampleArtboardId         = event.currentTarget.dataset.artboardId || null;
        this.specSampleValidationMessage   = null;
        this.showSpecSampleModal           = true;
    }

    closeSpecSampleModal() {
        this.showSpecSampleModal = false;
    }

    async handleSpecSampleSubmit() {
        this.specSampleValidationMessage = null;
        this.isSpecSampleSubmitting = true;
        try {
            await submitSpecSampleRequest({
                token         : this._token,
                requesterName : this.reviewerName.trim() || 'Customer',
                artboardId    : this._specSampleArtboardId
            });
            this.showSpecSampleModal = false;
            alert('Your spec sample request has been sent. Your representative will be in touch shortly.');
        } catch (err) {
            console.error('Spec sample request failed:', err);
            this.specSampleValidationMessage = 'Unable to send your request. Please try again.';
        } finally {
            this.isSpecSampleSubmitting = false;
        }
    }

    // ─── Request a Quote ─────────────────────────────────────────────────────

    handleQuoteRequest(event) {
        this._quoteArtboardName      = event.currentTarget.dataset.artboardName || null;
        this._quoteArtboardId        = event.currentTarget.dataset.artboardId || null;
        this.quoteQuantity           = null;
        this.quoteValidationMessage  = null;
        this.showQuoteModal          = true;
    }

    closeQuoteModal() {
        this.showQuoteModal = false;
    }

    stopPropagation(event) {
        event.stopPropagation();
    }

    handleQuoteQuantityChange(event) {
        this.quoteQuantity = parseInt(event.target.value, 10) || null;
    }

    async handleQuoteSubmit() {
        this.quoteValidationMessage = null;

        if (!this.quoteQuantity || this.quoteQuantity < 1) {
            this.quoteValidationMessage = 'Please enter a valid quantity.';
            return;
        }

        this.isQuoteSubmitting = true;
        try {
            await submitQuoteRequest({
                token               : this._token,
                requesterName       : this.reviewerName.trim() || 'Customer',
                artboardId          : this._quoteArtboardId,
                quantity            : this.quoteQuantity
            });
            this.showQuoteModal = false;
            alert('Your quote request has been sent. Your representative will be in touch shortly.');
        } catch (err) {
            console.error('Quote request failed:', err);
            this.quoteValidationMessage = 'Unable to send your request. Please try again.';
        } finally {
            this.isQuoteSubmitting = false;
        }
    }

    // ─── Image Lightbox ───────────────────────────────────────────────────────

    handleImageClick(event) {
        this.lightboxSrc = event.target.dataset.src;
    }

    closeLightbox() {
        this.lightboxSrc = null;
    }

    // ─── Submit ───────────────────────────────────────────────────────────────

    async handleSubmit() {
        this.validationMessage = null;

        if (!this.reviewerName.trim()) {
            this.validationMessage = 'Please enter your name before submitting.';
            return;
        }

        // Validate decisions for all non-dropped artboards
        for (const ab of this.artboards) {
            if (ab.isDropped) continue;
            if (!this._decisions[ab.artboardId]) {
                this.validationMessage = 'Please make a decision (approve or request changes) for every design before submitting.';
                return;
            }
            if (this._decisions[ab.artboardId].action === 'Changes Requested'
                && !this._decisions[ab.artboardId].comment?.trim()) {
                this.validationMessage = 'Please describe the changes needed for "' + ab.artboardName + '".';
                return;
            }
        }

        // Build decisions list (only non-dropped artboards)
        const decisions = this.artboards
            .filter(ab => !ab.isDropped && this._decisions[ab.artboardId])
            .map(ab => {
                const d = this._decisions[ab.artboardId];
                return {
                    artboardId   : String(ab.artboardId),
                    action       : String(d.action || ''),
                    comment      : String(d.comment || ''),
                    reviewerName : String(this.reviewerName.trim())
                };
            });

        console.log('artboardReviewPage submit payload:', JSON.stringify(decisions));

        if (decisions.length === 0 || decisions.some(d => !d.artboardId || !d.action)) {
            this.validationMessage = 'Something went wrong preparing your review. Please refresh the page and try again.';
            return;
        }

        const token = this._token;
        this.isSubmitting = true;

        try {
            const result = await submitReview({ token, decisionsJson: JSON.stringify(decisions) });
            if (result === 'success') {
                this.pageState = 'submitted';
                // Route the reviewer to the site home page after a moment on
                // the thank-you screen; the button offers an immediate exit.
                this._homeRedirectTimer = setTimeout(() => this._goHome(), 6000);
            } else {
                this.validationMessage = result;
            }
        } catch (error) {
            this.validationMessage = 'An error occurred while submitting. Please try again.';
            console.error('artboardReviewPage submit error:', error);
        } finally {
            this.isSubmitting = false;
        }
    }

    // ─── Private ──────────────────────────────────────────────────────────────

    handleGoHome() {
        this._goHome();
    }

    disconnectedCallback() {
        if (this._homeRedirectTimer) clearTimeout(this._homeRedirectTimer);
    }

    _goHome() {
        // The platform navigation service is the supported way to reach an
        // Experience site's Home page and works under LWS/Locker, where a
        // direct window.location write from a component can be blocked.
        try {
            this[NavigationMixin.Navigate]({
                type: 'comm__namedPage',
                attributes: { name: 'Home' }
            });
        } catch (error) {
            console.error('artboardReviewPage navigation error:', error);
            // basePath is the Experience site's URL base (e.g. '/shop');
            // empty when the component runs outside a site context.
            window.location.assign(`${basePath || ''}/`);
        }
    }

    _getTokenFromUrl() {
        const params = new URLSearchParams(window.location.search);
        return params.get('token');
    }
}