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
import getArtboardFileForZip from '@salesforce/apex/ArtboardReviewController.getArtboardFileForZip';

// Mirrors ArtboardReviewController.EMAIL_PATTERN; Apex re-validates.
const EMAIL_PATTERN = /^[A-Za-z0-9._%+\-']+@[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+$/;
const EMAIL_MAX_LENGTH = 80;

export default class ArtboardReviewPage extends NavigationMixin(LightningElement) {

    @track pageState    = 'loading'; // loading | error | ready | submitted
    @track branding     = {};
    @track session      = {};
    @track artboards    = [];
    @track errorMessage = null;
    @track reviewerName = '';
    @track reviewerEmail = '';
    @track lightboxSrc  = null;
    @track validationMessage = null;
    @track isSubmitting = false;
    @track isDownloading = false; // true while the ZIP is being built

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

    get downloadButtonLabel() {
        return this.isDownloading ? '⇩ Preparing ZIP…' : '⇩ Download Selected (.ZIP)';
    }

    get isDownloadDisabled() {
        return this.isDownloading || this.noFilesSelected;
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
                // Anything but an explicit false keeps the button visible.
                sampleRequestAllowed : ab.sampleRequestAllowed !== false,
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

    handleReviewerEmailChange(event) {
        this.reviewerEmail = event.target.value;
    }

    get _trimmedEmail() {
        return (this.reviewerEmail || '').trim();
    }

    _isValidEmail(email) {
        return !!email
            && email.length <= EMAIL_MAX_LENGTH
            && EMAIL_PATTERN.test(email);
    }

    // Optional email on quote / spec sample requests: blank is fine, but a
    // typo would silently lose the copy, so a non-blank value must be valid.
    _optionalEmailError() {
        const email = this._trimmedEmail;
        return email && !this._isValidEmail(email)
            ? 'Please enter a valid email address, or leave it blank.'
            : null;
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

    // ─── Download as ZIP ──────────────────────────────────────────────────────

    async handleDownloadSelected() {
        if (this.isDownloading) return; // ignore repeat clicks while a ZIP is being built

        const toDownload = this.artboards.filter(ab => ab.selected && ab.fileDownloadUrl);
        if (toDownload.length === 0) return;

        this.isDownloading = true;
        const fileEntries = [];
        const skipped     = [];
        const usedNames   = new Set();

        try {
            // The files live on the org's My Domain, which the browser can't read
            // from this site (no CORS), so Apex returns each file's bytes. One call
            // at a time: concurrent calls get batched into one request, and each
            // file needs its own transaction's heap.
            for (const ab of toDownload) {
                const label = ab.artboardName || ab.artboardId;
                try {
                    // eslint-disable-next-line no-await-in-loop
                    const file = await getArtboardFileForZip({ token: this._token, artboardId: ab.artboardId });
                    if (!file || !file.base64Data) {
                        skipped.push(label + ' (' + ((file && file.errorMessage) || 'file not available') + ')');
                        continue;
                    }
                    fileEntries.push({
                        name : this._uniqueZipName(file.fileName || label + '.jpg', usedNames),
                        data : this._base64ToBytes(file.base64Data)
                    });
                } catch (err) {
                    console.error('ZIP: could not load file for artboard', ab.artboardId, err);
                    // An expired or invalid token fails every call; stop and say so.
                    if (this._isTokenError(err)) throw err;
                    skipped.push(label + ' (' + this._errorText(err) + ')');
                }
            }

            if (fileEntries.length === 0) {
                alert('None of the selected files could be downloaded: ' + skipped.join('; ')
                    + '. Please contact your representative.');
                return;
            }

            const zipBytes = this._buildZip(fileEntries);
            this._saveBlob(new Blob([zipBytes], { type: 'application/zip' }), 'artboard-designs.zip');

            if (skipped.length) {
                alert('Your ZIP was downloaded, but these files were left out: ' + skipped.join('; ')
                    + '. Please contact your representative for them.');
            }
        } catch (err) {
            console.error('Download failed:', err);
            alert(this._isTokenError(err)
                ? this._errorText(err)
                : 'Download failed. Please try again or contact your representative.');
        } finally {
            this.isDownloading = false;
        }
    }

    _base64ToBytes(base64) {
        const binary = atob(base64);
        const bytes  = new Uint8Array(binary.length);
        for (let i = 0; i < binary.length; i++) {
            bytes[i] = binary.charCodeAt(i);
        }
        return bytes;
    }

    // Two artboards can share a file title; ZIP entries must have unique names.
    _uniqueZipName(name, usedNames) {
        let candidate = name;
        const dot  = name.lastIndexOf('.');
        const stem = dot > 0 ? name.substring(0, dot) : name;
        const ext  = dot > 0 ? name.substring(dot) : '';
        for (let n = 2; usedNames.has(candidate.toLowerCase()); n++) {
            candidate = stem + ' (' + n + ')' + ext;
        }
        usedNames.add(candidate.toLowerCase());
        return candidate;
    }

    _saveBlob(blob, fileName) {
        const url    = URL.createObjectURL(blob);
        const anchor = document.createElement('a');
        anchor.href     = url;
        anchor.download = fileName;
        anchor.style.display = 'none';
        document.body.appendChild(anchor); // Firefox needs the anchor in the DOM
        anchor.click();
        anchor.remove();
        // Revoking immediately can cancel the download in Firefox and Safari.
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        setTimeout(() => URL.revokeObjectURL(url), 60000);
    }

    _errorText(err) {
        return (err && err.body && err.body.message) || (err && err.message) || 'unknown error';
    }

    // AuraHandledException from token validation (expired / invalid link).
    _isTokenError(err) {
        const msg = this._errorText(err).toLowerCase();
        return msg.includes('token') || msg.includes('expired') || msg.includes('link');
    }

    /**
     * Builds a ZIP archive (STORE method — no compression) from an array of
     * { name: string, data: Uint8Array } entries. Pure JS; no library required.
     */
    _buildZip(files) {
        // CRC-32 lookup table
        const crcTable = (() => {
            const t = new Uint32Array(256);
            for (let i = 0; i < 256; i++) {
                let c = i;
                for (let j = 0; j < 8; j++) {
                    c = (c & 1) ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
                }
                t[i] = c;
            }
            return t;
        })();

        const crc32 = data => {
            let crc = 0xFFFFFFFF;
            for (let i = 0; i < data.length; i++) {
                crc = crcTable[(crc ^ data[i]) & 0xFF] ^ (crc >>> 8);
            }
            return (crc ^ 0xFFFFFFFF) >>> 0;
        };

        const enc = new TextEncoder();
        const now = new Date();
        const dosDate = ((now.getFullYear() - 1980) << 9) | ((now.getMonth() + 1) << 5) | now.getDate();
        const dosTime = (now.getHours() << 11) | (now.getMinutes() << 5) | Math.floor(now.getSeconds() / 2);

        const localHeaders  = [];
        const centralDirs   = [];
        let   offset = 0;

        for (const file of files) {
            const nameBytes = enc.encode(file.name);
            const crc       = crc32(file.data);
            const size      = file.data.length;

            const lh = new Uint8Array(30 + nameBytes.length);
            const lv = new DataView(lh.buffer);
            lv.setUint32(0,  0x04034b50, true);
            lv.setUint16(4,  20,         true);
            lv.setUint16(6,  0x0800,     true);  // UTF-8 file names
            lv.setUint16(8,  0,          true);  // STORE
            lv.setUint16(10, dosTime,    true);
            lv.setUint16(12, dosDate,    true);
            lv.setUint32(14, crc,        true);
            lv.setUint32(18, size,       true);
            lv.setUint32(22, size,       true);
            lv.setUint16(26, nameBytes.length, true);
            lv.setUint16(28, 0,          true);
            lh.set(nameBytes, 30);

            const cd = new Uint8Array(46 + nameBytes.length);
            const cv = new DataView(cd.buffer);
            cv.setUint32(0,  0x02014b50, true);
            cv.setUint16(4,  20,         true);
            cv.setUint16(6,  20,         true);
            cv.setUint16(8,  0x0800,     true);  // UTF-8 file names
            cv.setUint16(10, 0,          true);
            cv.setUint16(12, dosTime,    true);
            cv.setUint16(14, dosDate,    true);
            cv.setUint32(16, crc,        true);
            cv.setUint32(20, size,       true);
            cv.setUint32(24, size,       true);
            cv.setUint16(28, nameBytes.length, true);
            cv.setUint16(30, 0, true);
            cv.setUint16(32, 0, true);
            cv.setUint16(34, 0, true);
            cv.setUint16(36, 0, true);
            cv.setUint32(38, 0, true);
            cv.setUint32(42, offset, true);
            cd.set(nameBytes, 46);

            localHeaders.push({ header: lh, data: file.data });
            centralDirs.push(cd);
            offset += 30 + nameBytes.length + size;
        }

        const cdSize  = centralDirs.reduce((s, e) => s + e.length, 0);
        const total   = offset + cdSize + 22;
        const result  = new Uint8Array(total);
        let   pos     = 0;

        for (const { header, data } of localHeaders) {
            result.set(header, pos); pos += header.length;
            result.set(data,   pos); pos += data.length;
        }

        const cdStart = pos;
        for (const entry of centralDirs) {
            result.set(entry, pos); pos += entry.length;
        }

        const eocd = new Uint8Array(22);
        const ev   = new DataView(eocd.buffer);
        ev.setUint32(0,  0x06054b50,          true);
        ev.setUint16(4,  0,                   true);
        ev.setUint16(6,  0,                   true);
        ev.setUint16(8,  localHeaders.length, true);
        ev.setUint16(10, localHeaders.length, true);
        ev.setUint32(12, cdSize,              true);
        ev.setUint32(16, cdStart,             true);
        ev.setUint16(20, 0,                   true);
        result.set(eocd, pos);

        return result;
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
        this.specSampleValidationMessage = this._optionalEmailError();
        if (this.specSampleValidationMessage) return;

        this.isSpecSampleSubmitting = true;
        try {
            await submitSpecSampleRequest({
                token          : this._token,
                requesterName  : this.reviewerName.trim() || 'Customer',
                artboardId     : this._specSampleArtboardId,
                requesterEmail : this._trimmedEmail || null
            });
            this.showSpecSampleModal = false;
            alert('Your spec sample request has been sent. Your representative will be in touch shortly.');
        } catch (err) {
            console.error('Spec sample request failed:', err);
            // Apex sends user-facing text for a blocked style or a bad email.
            this.specSampleValidationMessage = (err && err.body && err.body.message)
                || 'Unable to send your request. Please try again.';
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

        this.quoteValidationMessage = this._optionalEmailError();
        if (this.quoteValidationMessage) return;

        this.isQuoteSubmitting = true;
        try {
            await submitQuoteRequest({
                token               : this._token,
                requesterName       : this.reviewerName.trim() || 'Customer',
                artboardId          : this._quoteArtboardId,
                quantity            : this.quoteQuantity,
                requesterEmail      : this._trimmedEmail || null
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

        if (!this._isValidEmail(this._trimmedEmail)) {
            this.validationMessage = 'Please enter a valid email address before submitting.';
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
                    reviewerName : String(this.reviewerName.trim()),
                    reviewerEmail: this._trimmedEmail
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
