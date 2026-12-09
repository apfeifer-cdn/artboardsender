import { LightningElement, api, wire, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { refreshApex } from '@salesforce/apex';
import { updateRecord } from 'lightning/uiRecordApi';

import getArtboardsForOpportunity from '@salesforce/apex/ArtboardManagerController.getArtboardsForOpportunity';
import getOpportunityProducts     from '@salesforce/apex/ArtboardManagerController.getOpportunityProducts';
import createArtboard             from '@salesforce/apex/ArtboardManagerController.createArtboard';
import createArtboardsFromProducts from '@salesforce/apex/ArtboardManagerController.createArtboardsFromProducts';
import cancelArtboard             from '@salesforce/apex/ArtboardManagerController.cancelArtboard';
import resetArtboardForRevision   from '@salesforce/apex/ArtboardManagerController.resetArtboardForRevision';
import getCommentHistory          from '@salesforce/apex/ArtboardManagerController.getCommentHistory';
import getActiveReviewUrl         from '@salesforce/apex/ArtboardManagerController.getActiveReviewUrl';
import dropArtboard               from '@salesforce/apex/ArtboardManagerController.dropArtboard';
import restoreArtboard            from '@salesforce/apex/ArtboardManagerController.restoreArtboard';

import OPPORTUNITY_REVIEW_STATUS from '@salesforce/schema/Opportunity.Artboard_Review_Status__c';

// Status → badge CSS class
const STATUS_CLASS_MAP = {
    'Draft'             : 'slds-theme_default',
    'Pending Review'    : 'slds-theme_warning',
    'Changes Requested' : 'slds-theme_error',
    'Approved'          : 'slds-theme_success',
    'Cancelled'         : 'slds-theme_shade',
    'Dropped'           : 'slds-theme_shade'
};

// Statuses that can still be cancelled (Cancelled is terminal).
const isCancellable = ab => ab.status !== 'Cancelled';

// A Draft with no art file yet: no linked file and none waiting from the design tool.
const isDraftWithoutArt = ab =>
    ab.status === 'Draft' && !ab.fileDownloadUrl && ab.fileStatus !== 'available';

export default class ArtboardManagerPanel extends LightningElement {

    @api recordId; // Opportunity Id

    @track artboards        = [];
    @track isLoading        = false;
    @track errorMessage     = null;
    @track activeReviewUrl  = null;

    // Add modal state
    @track showAddModal           = false;
    @track productOptions         = [];
    @track isLoadingProducts      = false;
    @track showManualEntry        = false;
    @track newArtboardProductCode = '';
    @track newArtboardEndUserId   = null;
    @track newArtboardNotes       = '';
    @track isCreating             = false;

    // Bulk cancel state
    @track isCancellingBulk       = false;
    _selectedIds = new Set(); // survives wire refreshes so a re-check keeps the selection

    // Comments modal state
    @track showCommentsModal = false;
    @track commentHistory    = [];

    _wiredArtboardsResult;
    _wiredReviewUrlResult;

    // ─── Wire ─────────────────────────────────────────────────────────────────

    @wire(getArtboardsForOpportunity, { opportunityId: '$recordId' })
    wiredArtboards(result) {
        this._wiredArtboardsResult = result;
        if (result.data) {
            // Drop selections for artboards that are gone or no longer cancellable.
            const stillSelectable = new Set(
                result.data.filter(isCancellable).map(ab => ab.id)
            );
            this._selectedIds = new Set(
                [...this._selectedIds].filter(id => stillSelectable.has(id))
            );
            this.artboards = result.data.map(ab => this._decorateArtboard(ab));
            this.errorMessage = null;
        } else if (result.error) {
            this.errorMessage = 'Failed to load artboards.';
            console.error(result.error);
        }
    }

    @wire(getActiveReviewUrl, { opportunityId: '$recordId' })
    wiredReviewUrl(result) {
        this._wiredReviewUrlResult = result;
        if (result.data) {
            this.activeReviewUrl = result.data;
        }
    }

    _decorateArtboard(ab) {
        return {
            ...ab,
            statusClass         : STATUS_CLASS_MAP[ab.status] || '',
            isChangesRequested  : ab.status === 'Changes Requested',
            isDropped           : ab.status === 'Dropped',
            isFileAvailable     : ab.fileStatus === 'available',
            isFileMissing       : ab.fileStatus === 'missing' && !ab.fileDownloadUrl,
            isFileLinked        : ab.fileStatus === 'linked',
            isSelectable        : isCancellable(ab),
            selected            : this._selectedIds.has(ab.id)
        };
    }

    // Re-renders the cards after the selection set changes.
    _applySelection() {
        this.artboards = this.artboards.map(ab => ({ ...ab, selected: this._selectedIds.has(ab.id) }));
    }

    // ─── Computed Properties ──────────────────────────────────────────────────

    get isEmpty() {
        return !this.isLoading && (!this.artboards || this.artboards.length === 0);
    }

    get isSendDisabled() {
        // Enable "Send for Review" only if there are eligible artboards
        // AND all eligible artboards have a file (linked or available via integration)
        const eligible = this.artboards.filter(
            ab => ab.status === 'Draft' || ab.status === 'Changes Requested'
        );
        if (eligible.length === 0) return true;
        const allHaveFiles = eligible.every(
            ab => ab.fileDownloadUrl || ab.isFileAvailable
        );
        return !allHaveFiles;
    }

    get missingFileCount() {
        return this.artboards.filter(ab => ab.isFileMissing).length;
    }

    // ─── Bulk Cancel ──────────────────────────────────────────────────────────

    get selectableArtboards() {
        return this.artboards.filter(ab => ab.isSelectable);
    }

    get isSelectAllDisabled() {
        return this.isCancellingBulk || this.selectableArtboards.length === 0;
    }

    get allSelectableSelected() {
        const selectable = this.selectableArtboards;
        return selectable.length > 0 && selectable.every(ab => this._selectedIds.has(ab.id));
    }

    get selectedArtboardCount() {
        return this._selectedIds.size;
    }

    get draftsWithoutArt() {
        return this.artboards.filter(isDraftWithoutArt);
    }

    get draftsWithoutArtCount() {
        return this.draftsWithoutArt.length;
    }

    get selectDraftsWithoutArtLabel() {
        return `Select drafts without art (${this.draftsWithoutArtCount})`;
    }

    get cancelSelectedLabel() {
        if (this.isCancellingBulk) return 'Cancelling…';
        const n = this.selectedArtboardCount;
        return n > 0 ? `Cancel Selected (${n})` : 'Cancel Selected';
    }

    get isCancelSelectedDisabled() {
        return this.isCancellingBulk || this.selectedArtboardCount === 0;
    }

    handleSelectArtboard(event) {
        const id = event.target.dataset.id;
        if (event.target.checked) this._selectedIds.add(id);
        else this._selectedIds.delete(id);
        this._applySelection();
    }

    handleSelectAllArtboards(event) {
        this._selectedIds = event.target.checked
            ? new Set(this.selectableArtboards.map(ab => ab.id))
            : new Set();
        this._applySelection();
    }

    handleSelectDraftsWithoutArt() {
        this._selectedIds = new Set(this.draftsWithoutArt.map(ab => ab.id));
        this._applySelection();
    }

    // Re-runs the file lookup so art uploaded since the page loaded shows up.
    async handleRecheckFiles() {
        this.isLoading = true;
        try {
            await refreshApex(this._wiredArtboardsResult);
        } finally {
            this.isLoading = false;
        }
    }

    async handleCancelSelected() {
        const selected = this.artboards.filter(ab => this._selectedIds.has(ab.id));
        if (selected.length === 0) return;

        const nonDraft = selected.filter(ab => ab.status !== 'Draft').length;
        let prompt = `Cancel ${selected.length} artboard${selected.length === 1 ? '' : 's'}?`;
        if (nonDraft > 0) {
            prompt += `\n\n${nonDraft} of them ${nonDraft === 1 ? 'is' : 'are'} already sent for review or reviewed.`;
        }
        // eslint-disable-next-line no-alert
        if (!window.confirm(prompt)) return;

        this.isCancellingBulk = true;
        const failures = await this._cancelArtboards(selected);
        this.isCancellingBulk = false;

        if (failures.length === 0) {
            // Same full reload as after adding, so every component on the page is current.
            this._reloadPage();
            return;
        }
        this._selectedIds = new Set(failures.map(f => f.artboard.id));
        await refreshApex(this._wiredArtboardsResult);
        const cancelled = selected.length - failures.length;
        this.dispatchEvent(new ShowToastEvent({
            title   : cancelled > 0 ? 'Some artboards were not cancelled' : 'Cancel failed',
            message : `${cancelled} cancelled. Not cancelled: `
                + failures.map(f => `${f.artboard.name} (${f.message})`).join('; '),
            variant : cancelled > 0 ? 'warning' : 'error',
            mode    : 'sticky'
        }));
    }

    /**
     * Cancels each artboard with the existing single-record cancelArtboard
     * method, so every cancel runs exactly the same server logic as the
     * per-card menu. The calls are issued together; the framework batches
     * them into one request with one transaction per artboard, so one
     * failure doesn't undo the others. Resolves to the failures.
     */
    async _cancelArtboards(artboards) {
        const results = await Promise.allSettled(
            artboards.map(ab => cancelArtboard({ artboardId: ab.id }))
        );
        const failures = [];
        results.forEach((res, i) => {
            if (res.status === 'rejected') {
                failures.push({
                    artboard : artboards[i],
                    message  : res.reason?.body?.message || 'unknown error'
                });
            }
        });
        return failures;
    }

    _reloadPage() {
        // A full reload refreshes this panel and every other component on the
        // record page (related lists, highlights), which refreshApex alone does not.
        window.location.reload();
    }

    // ─── Add Artboard Modal ───────────────────────────────────────────────────

    async handleAddArtboard() {
        this.productOptions         = [];
        this.showManualEntry        = false;
        this.newArtboardProductCode = '';
        this.newArtboardEndUserId   = null;
        this.newArtboardNotes       = '';
        this.showAddModal           = true;
        this.isLoadingProducts      = true;
        try {
            const products = await getOpportunityProducts({ opportunityId: this.recordId });
            this.productOptions = (products || []).map(p => this._buildProductOption(p));
        } catch (error) {
            console.error('Failed to load opportunity products:', error);
            this.productOptions = [];
        } finally {
            this.isLoadingProducts = false;
        }
    }

    /**
     * A product already on the panel can be added again ("try again") when
     * every live artboard for it is a Draft without art: creating replaces
     * those drafts (they are cancelled first). A product whose artboards are
     * all Cancelled can be added fresh. Anything else stays "Already added".
     */
    _buildProductOption(p) {
        const code     = (p.productCode || '').toUpperCase();
        const existing = this.artboards.filter(ab => (ab.name || '').toUpperCase() === code);
        const live     = existing.filter(isCancellable);
        const replacesDrafts = p.alreadyAdded && live.length > 0 && live.every(isDraftWithoutArt);
        const onlyCancelled  = p.alreadyAdded && existing.length > 0 && live.length === 0;
        const blocked        = p.alreadyAdded && !replacesDrafts && !onlyCancelled;
        return {
            ...p,
            alreadyAdded   : blocked,
            replacesDrafts,
            replaceIds     : replacesDrafts ? live.map(ab => ab.id) : [],
            selected       : false,
            disabled       : blocked,
            qtyLabel       : p.quantity != null ? 'Qty ' + p.quantity : ''
        };
    }

    get hasReplaceableProducts() {
        return this.productOptions.some(p => p.replacesDrafts);
    }

    closeAddModal() {
        this.showAddModal = false;
    }

    get hasAvailableProducts() {
        return this.productOptions.some(p => !p.alreadyAdded);
    }

    get allAvailableSelected() {
        const available = this.productOptions.filter(p => !p.alreadyAdded);
        return available.length > 0 && available.every(p => p.selected);
    }

    get selectedCount() {
        return this.productOptions.filter(p => p.selected).length;
    }

    get createButtonLabel() {
        if (this.showManualEntry) return 'Create Artboard';
        const n = this.selectedCount;
        return n > 1 ? `Create ${n} Artboards` : 'Create Artboard';
    }

    get isCreateDisabled() {
        if (this.isCreating) return true;
        if (this.showManualEntry) return !this.newArtboardProductCode?.trim();
        return this.selectedCount === 0;
    }

    handleProductToggle(event) {
        const code = event.target.dataset.code;
        const checked = event.target.checked;
        this.productOptions = this.productOptions.map(p =>
            p.productCode === code ? { ...p, selected: checked } : p
        );
    }

    handleSelectAll(event) {
        const checked = event.target.checked;
        this.productOptions = this.productOptions.map(p =>
            p.alreadyAdded ? p : { ...p, selected: checked }
        );
    }

    toggleManualEntry() {
        this.showManualEntry = !this.showManualEntry;
    }

    handleProductCodeChange(event) {
        this.newArtboardProductCode = event.target.value;
    }

    handleEndUserChange(event) {
        this.newArtboardEndUserId = event.detail.recordId;
    }

    handleNotesChange(event) {
        this.newArtboardNotes = event.target.value;
    }

    async handleCreateArtboard() {
        this.isCreating = true;
        let reloading = false;
        try {
            if (this.showManualEntry) {
                if (!this.newArtboardProductCode?.trim()) {
                    this.dispatchEvent(new ShowToastEvent({
                        title   : 'Missing Product Code',
                        message : 'Please enter the product code (e.g. C26-A1B2C).',
                        variant : 'warning'
                    }));
                    return;
                }
                // Manual entry for a code whose only artboards are drafts
                // without art replaces them, as the product list does.
                const manualCode = this.newArtboardProductCode.trim().toUpperCase();
                const sameCode = this.artboards.filter(ab => (ab.name || '').toUpperCase() === manualCode);
                const liveSameCode = sameCode.filter(isCancellable);
                if (liveSameCode.length > 0 && liveSameCode.every(isDraftWithoutArt)) {
                    await this._replaceDrafts(liveSameCode);
                }
                await createArtboard({
                    opportunityId : this.recordId,
                    productCode   : this.newArtboardProductCode.trim(),
                    endUserId     : this.newArtboardEndUserId,
                    internalNotes : this.newArtboardNotes
                });
                this.dispatchEvent(new ShowToastEvent({
                    title   : 'Artboard Created',
                    message : this.newArtboardProductCode.trim().toUpperCase() + ' added.',
                    variant : 'success'
                }));
            } else {
                const selectedProducts = this.productOptions.filter(p => p.selected);
                const codes = selectedProducts.map(p => p.productCode);
                if (codes.length === 0) {
                    this.dispatchEvent(new ShowToastEvent({
                        title   : 'Select Products',
                        message : 'Select at least one product to create artboards for.',
                        variant : 'warning'
                    }));
                    return;
                }
                const toReplace = this.artboards.filter(ab =>
                    selectedProducts.some(p => p.replaceIds.includes(ab.id))
                );
                if (toReplace.length > 0) {
                    await this._replaceDrafts(toReplace);
                }
                const created = await createArtboardsFromProducts({
                    opportunityId : this.recordId,
                    productCodes  : codes,
                    endUserId     : this.newArtboardEndUserId,
                    internalNotes : this.newArtboardNotes
                });
                this.dispatchEvent(new ShowToastEvent({
                    title   : created === 1 ? 'Artboard Created' : 'Artboards Created',
                    message : created + ' artboard' + (created === 1 ? '' : 's') + ' added. Upload the JPG file' + (created === 1 ? '' : 's') + ' to continue.',
                    variant : 'success'
                }));
            }
            this.showAddModal = false;
            // Reload so the new artboards appear without a manual refresh.
            // isCreating stays true so nothing can be clicked again while
            // the page reloads.
            reloading = true;
            this._reloadPage();
        } catch (error) {
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Error',
                message : error.body?.message || error.message || 'Failed to create artboard.',
                variant : 'error'
            }));
            // Drafts may have been cancelled before the create failed; show
            // the current state so the user can simply try again.
            refreshApex(this._wiredArtboardsResult);
        } finally {
            if (!reloading) this.isCreating = false;
        }
    }

    // Cancels the drafts being replaced; throws if any can't be cancelled so
    // no duplicate artboard is created alongside a surviving draft.
    async _replaceDrafts(drafts) {
        const failures = await this._cancelArtboards(drafts);
        if (failures.length > 0) {
            throw new Error('Could not replace the existing draft for '
                + failures.map(f => `${f.artboard.name} (${f.message})`).join('; ')
                + '. Nothing new was created for it.');
        }
    }

    handleImageError(event) {
        // Hide broken image and show a placeholder instead
        event.target.style.display = 'none';
    }

    // ─── Start Review ─────────────────────────────────────────────────────────

    async handleStartReview() {
        this.isLoading = true;
        try {
            await updateRecord({
                fields: {
                    Id: this.recordId,
                    [OPPORTUNITY_REVIEW_STATUS.fieldApiName]: 'Ready to Send'
                }
            });
            await refreshApex(this._wiredArtboardsResult);
            await refreshApex(this._wiredReviewUrlResult);
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Review Link Ready',
                message : 'Copy the review link below and share it with the distributor.',
                variant : 'success'
            }));
        } catch (error) {
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Error',
                message : error.body?.message || 'Failed to start review.',
                variant : 'error'
            }));
        } finally {
            this.isLoading = false;
        }
    }

    // ─── Copy Review Link ─────────────────────────────────────────────────────

    handleCopyLink() {
        navigator.clipboard.writeText(this.activeReviewUrl).then(() => {
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Copied',
                message : 'Review link copied to clipboard.',
                variant : 'success'
            }));
        });
    }

    // ─── Actions Menu ─────────────────────────────────────────────────────────

    async handleMenuSelect(event) {
        const action    = event.detail.value;
        const artboardId = event.target.dataset.id;

        switch (action) {
            case 'viewComments':
                await this.loadCommentHistory(artboardId);
                break;
            case 'resetRevision':
                await this.resetForRevision(artboardId);
                break;
            case 'drop':
                await this.dropArtboardById(artboardId);
                break;
            case 'restore':
                await this.restoreArtboardById(artboardId);
                break;
            case 'cancel':
                await this.cancelArtboardById(artboardId);
                break;
        }
    }

    async loadCommentHistory(artboardId) {
        try {
            this.commentHistory = await getCommentHistory({ artboardId });
            this.showCommentsModal = true;
        } catch (error) {
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Error',
                message : 'Failed to load comment history.',
                variant : 'error'
            }));
        }
    }

    closeCommentsModal() {
        this.showCommentsModal = false;
        this.commentHistory = [];
    }

    async resetForRevision(artboardId) {
        try {
            await resetArtboardForRevision({ artboardId });
            await refreshApex(this._wiredArtboardsResult);
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Ready for Upload',
                message : 'Artboard reset to Draft. Upload the revised file.',
                variant : 'success'
            }));
        } catch (error) {
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Error',
                message : error.body?.message || 'Failed to reset artboard.',
                variant : 'error'
            }));
        }
    }

    async cancelArtboardById(artboardId) {
        const confirmed = window.confirm('Are you sure you want to cancel this artboard?');
        if (!confirmed) return;
        try {
            await cancelArtboard({ artboardId });
            await refreshApex(this._wiredArtboardsResult);
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Cancelled',
                message : 'Artboard has been cancelled.',
                variant : 'warning'
            }));
        } catch (error) {
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Error',
                message : error.body?.message || 'Failed to cancel artboard.',
                variant : 'error'
            }));
        }
    }

    // ─── Drop / Restore ───────────────────────────────────────────────────────

    async dropArtboardById(artboardId) {
        const confirmed = window.confirm('Drop this style? It will be removed from the active review. You can restore it later.');
        if (!confirmed) return;
        try {
            await dropArtboard({ artboardId });
            await refreshApex(this._wiredArtboardsResult);
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Style Dropped',
                message : 'Artboard marked as Dropped.',
                variant : 'warning'
            }));
        } catch (error) {
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Error',
                message : error.body?.message || 'Failed to drop artboard.',
                variant : 'error'
            }));
        }
    }

    async restoreArtboardById(artboardId) {
        try {
            await restoreArtboard({ artboardId });
            await refreshApex(this._wiredArtboardsResult);
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Style Restored',
                message : 'Artboard restored to Draft.',
                variant : 'success'
            }));
        } catch (error) {
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Error',
                message : error.body?.message || 'Failed to restore artboard.',
                variant : 'error'
            }));
        }
    }
}
